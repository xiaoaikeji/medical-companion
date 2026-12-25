module Marketing
  module Coupons
    module_function

    def issue!(offer:, user:, number:, source:, app: nil, actor: nil, reason: nil, version: nil)
      raise Denied unless source.in?(%w[admin claim newcomer]) && (source == "admin") == !!actor

      Marketing.run("coupon", "issue", user: user, number: number, app: app, actor: actor, permission: :issue,
        reason: reason, source: source, offer: offer.id, version: version) do
        Category.synchronize!(shared: true)
        row = MarketingOffer.lock.find_by!(kind: "coupon", id: offer.id)
        raise Error, "活动已更新，请刷新后重新确认" if version && version.to_s != row.lock_version.to_s
        row.check_capacity!(user)
        if source == "newcomer"
          raise Denied unless Marketing.coupons.respond_to?(:newcomer?) && Marketing.coupons.newcomer?(user, row, number)
        end
        terms = row.snapshot
        now = Time.current
        PeizhenCoupons.check!(terms, source, now) if Marketing.coupons == PeizhenMarketing
        if Marketing.coupons == PeizhenMarketing && terms["scope"] == "all"
          terms["items"] = Catalog.options(admin: actor).items.keys
          raise Error, "没有可领用的服务" if terms["items"].empty?
        end
        if terms["scope"] == "category"
          raise Error, "请恢复原分类目录后再发放" unless Catalog.source&.kind == terms["kind"] && Catalog.policy
          options = Catalog.options(admin: actor)
          terms["items"] = options.search(category_id: terms["category_id"]).map(&:id)
          options.verify!(terms["items"])
          if actor && terms["items"].sort != Catalog.options.search(category_id: terms["category_id"]).map(&:id).sort
            raise Denied
          end
        elsif terms["scope"] == "items"
          Catalog.options(admin: actor).verify!(terms["items"])
        end
        if Marketing.coupons == PeizhenMarketing && terms["items"]
          terms["names"] = Service.where(code: terms["items"]).pluck(:code, :name).to_h
        end
        if terms["scope"] == "plans"
          raise Error, "适用套餐不可售" unless Marketing.plans &&
            MarketingOffer.where(id: terms["plans"], kind: "plan", enabled: true).count == terms["plans"].size
        end
        first = terms["start"] ? Time.iso8601(terms["start"]) : now
        last = terms["end"] ? Time.iso8601(terms["end"]) : now + terms.fetch("days").days
        raise Error, "活动已到期" if last <= now
        { coupon: row.coupons.create!(user: user, app: app, snapshot: terms, source: source, state: "available", starts_at: first, expires_at: last) }
      end.coupon
    end

    # Lines use actual selling prices in cents. No unscoped fallback for an empty set.
    def quote(coupon:, user:, lines:)
      raise Denied unless Marketing.coupons && coupon.user_id == user.id
      rule = coupon.snapshot
      return { error: "券已过期、未生效、已占用或已使用" } unless coupon.status == "available"

      subtotal = lines.sum do |line|
        raise Error, "售价无效" unless line[:cents].is_a?(Integer) && line[:cents] >= 0
        match = if line.key?(:plan)
          rule["scope"] == "plans" && rule.fetch("plans").include?(line[:plan])
        else
          line[:item].present? && ((rule["scope"] == "all" && (!rule["items"] || rule["items"].include?(line[:item]))) || %w[items category].include?(rule["scope"]) && rule.fetch("items").include?(line[:item]))
        end
        match ? line[:cents] : 0
      end
      return { error: "不在适用范围内" } if subtotal.zero?
      if Marketing.coupons == PeizhenMarketing && subtotal < rule.fetch("minimum")
        return { error: "符合范围的售价还差 #{Yuan.format(rule['minimum'] - subtotal)}" }
      end
      return { error: "符合范围的实际售价未达门槛" } if subtotal < rule.fetch("minimum")

      { discount: [ subtotal, rule.fetch("discount") ].min, points: rule.fetch("points") }
    end

    def hold!(coupon:, user:, number:, lines:)
      Marketing.run("coupon", "hold", user: user, number: number, id: coupon.id, lines: lines) do
        row = Coupon.lock.find(coupon.id)
        result = quote(coupon: row, user: user, lines: lines)
        raise Error, result[:error] if result[:error]

        row.update!(state: "held", order_number: number)
        { coupon: row, result: result }
      end
    end

    def settle!(coupon:, user:, number:, outcome:)
      raise Pending, "支付未明，保留占用" unless outcome.in?(%w[paid closed])
      Marketing.run("coupon", "settle", user: user, number: number, id: coupon.id, outcome: outcome, active: false) do
        Appointments::Reservation.verify!(number, user.id, outcome) if Marketing.coupons == PeizhenMarketing
        row = original!(coupon, user, number, "held")
        row.update!(state: outcome == "paid" ? "used" : available_state(row))
        { coupon: row }
      end
    end

    def return!(coupon:, user:, number:, refund:, responsibility: :user, reissue: false)
      extra = reissue ? { reissue: true } : {}
      Marketing.run("coupon", "return", user: user, number: number, id: coupon.id, refund: refund,
        responsibility: responsibility, active: false, **extra) do
        row = original!(coupon, user, number, "used")
        raise Denied if reissue && Marketing.coupons != PeizhenMarketing
        row.update!(state: available_state(row)) unless reissue
        if !reissue && Marketing.coupons == PeizhenMarketing && row.state == "expired" && responsibility == :unknown
          raise Appointments::Cancellation::BenefitReview
        end
        if reissue || (Marketing.coupons == PeizhenMarketing && responsibility == :platform && row.state == "expired")
          Marketing.run("coupon", "replace", user: user, number: number, id: row.id, refund: refund, active: false) do
            now = Time.current
            replacement(row, user, now + PeizhenCoupons.reissue_days.days, now)
          end
        end
        { coupon: row }
      end
    end

    def replaceable?(coupon)
      !Marketing.coupons.respond_to?(:allow_replacement?) || Marketing.coupons.allow_replacement?(coupon)
    end

    def replace!(coupon:, user:, number:, actor:, reason:, expires_at:)
      raise Denied unless actor
      Marketing.run("coupon", "replace", user: user, number: number, id: coupon.id, actor: actor,
        permission: :replace, reason: reason, expires_at: expires_at) do
        row = Coupon.lock.find(coupon.id)
        raise Denied unless row.user_id == user.id && row.status == "expired" && !row.replacement_for_id && number == row.order_number
        raise Denied if row.app_id && !Admins::UserAccess.new(Admin.find(actor.id)).apps.exists?(row.app_id)
        raise Error, "须先按原单返券" unless row.marketing_events.exists?(action: "return", number: number)
        raise Error, "原单已返券，不能再次补发" unless replaceable?(row)
        raise Error, "补券截止时间无效" unless expires_at > Time.current
        replacement(row, user, expires_at, Time.current)
      end.coupon
    end

    def replacement(row, user, expires_at, now)
      row.update!(state: "replaced")
      { coupon: row.marketing_offer.coupons.create!(user: user, app: row.app, snapshot: row.snapshot, replacement_for: row,
        source: "replacement", state: "available", starts_at: now, expires_at: expires_at) }
    end
    private_class_method :replacement

    def original!(coupon, user, order, state)
      row = Coupon.lock.find(coupon.id)
      raise Denied unless row.user_id == user.id && row.order_number == order && row.state == state
      row
    end

    def available_state(row) = row.expires_at > Time.current ? "available" : "expired"
  end
end
