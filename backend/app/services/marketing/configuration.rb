module Marketing
  module Configuration
    module_function

    def current(kind)
      Setting.find_by(key: "marketing_#{kind}")&.settings || { "version" => 0 }
    end

    def defaults!(kind, actor:, version:, days:, reason: nil, gift_hours: nil, points: nil, reissue_days: nil)
      Setting.transaction do
        admin = Marketing.authorize!(kind, actor, :configure)
        key = "marketing_#{kind}"
        Setting.insert_all([ { key: key } ], unique_by: :key)
        row = Setting.lock.find_by!(key: key)
        prior = row.settings
        raise Error, "设置已变化，请刷新" unless prior.fetch("version", 0).to_s == version.to_s
        value = duration(days) if days.present?

        updated = prior.merge("days" => value, "version" => version.to_i + 1)
        updated["gift_hours"] = duration(gift_hours) if kind == "plan" && gift_hours
        updated["points"] = points == "1" if kind == "coupon" && points && Points.enabled?
        row.update!(settings: updated)
        after = row.settings
        if kind == "coupon" && Marketing.coupons == PeizhenMarketing && !reissue_days.nil?
          prior, after = PeizhenCoupons.save_reissue_days(prior, after, duration(reissue_days))
        end
        audit(kind, "configure", row, admin, prior, after)
      end
    end

    def save!(offer, input, actor:, confirmation: nil, preview: false)
      change_offer!(offer, input, actor: actor, confirmation: confirmation, preview: preview) do |admin|
        assign_offer(offer, input, admin)
      end
    end

    def status!(offer, input, actor:)
      change_offer!(offer, input, actor: actor) do |admin|
        raise Error, "请选择启用或停用" unless input["enabled"].in?(%w[0 1])
        raise Error, "状态已变化，请刷新" if offer.enabled? == (input["enabled"] == "1")

        if offer.enabled?
          offer.enabled = false
        else
          # Recheck the saved rules under lock. A quick action must never rewrite terms.
          fields = edit_fields(offer).merge("enabled" => "1")
          # Older offers can carry per-group weights without the newer unequal flag.
          fields.delete("unequal") if offer.kind == "plan" && offer.terms["unequal"] == false && fields.dig("groups", "0", "reference")
          assign_offer(offer, fields, admin)
          raise Error, "适用项目或规则已变化，请编辑后再启用" if (offer.changed - [ "enabled" ]).any?
        end
      end
    end

    def edit_fields(offer)
      terms = offer.terms
      fields = offer.attributes.merge(terms).merge("version" => offer.lock_version, "enabled" => offer.enabled ? "1" : "0",
        "points" => terms["points"] ? "1" : "0", "gift" => terms["gift"] ? "1" : "0")
      %w[discount minimum price].each { |key| fields[key] = (terms[key].to_d / 100).to_s("F") if terms[key] }
      %w[unequal reward_enabled redeem].each { |key| fields[key] = terms[key] ? "1" : "0" }
      if offer.kind == "coupon"
        fields["channels"] ||= %w[admin claim]
        terms.fetch("inactive", {}).slice("days", "start", "finish").each { |key, value| fields["retained_#{key}"] = value }
        fields["claim_start"] = Time.iso8601(terms["claim_from"]).in_time_zone.to_date.iso8601 if terms["claim_from"]
        fields["claim_finish"] = Time.iso8601(terms["claim_until"]).in_time_zone.to_date.yesterday.iso8601 if terms["claim_until"]
        fields["period"] = terms["start"] ? "fixed" : "days"
        fields["start"] = Time.iso8601(terms["start"]).in_time_zone.to_date.iso8601 if terms["start"]
        fields["finish"] = Time.iso8601(terms["end"]).in_time_zone.to_date.yesterday.iso8601 if terms["end"]
      else
        inactive = terms.fetch("inactive", {})
        fields["retained_days"] = inactive["activate_days"] if inactive.key?("activate_days")
        fields["retained_gift"] = "1" if inactive["gift"]
        fields["groups"] = terms["groups"].each_with_index.to_h { |(title, group), i| [ i.to_s, group.merge("key" => title, "title" => group["title"] || title,
          "reference" => ((group["reference_cents"].to_d / 100).to_s("F") if group["reference_cents"])) ] }
        fields["unequal"] = "1" if fields.dig("groups", "0", "reference")
        fields["groups"].each_value do |group|
          reference = inactive.dig("references", group["key"])
          group["retained_reference"] = (reference.to_d / 100).to_s("F") if reference
        end
      end
      fields
    end

    def assign_offer(offer, input, admin)
      kind = offer.kind
      offer.name = input["name"].to_s.strip
      offer.enabled = input["enabled"] == "1"
      limited = Marketing.policy(kind) != PeizhenMarketing
      offer.stock = if !limited && kind == "plan" && input["stock"].to_s == "0"
        0
      elsif limited || input["stock"].present?
        integer(input["stock"])
      end
      offer.per_user = (integer(input["per_user"]) if limited || input["per_user"].present?)
      if offer.persisted? && offer.stock && offer.allocations.count > offer.stock
        raise Error, "总量不能少于已领取或已占库存"
      end
      if kind == "coupon"
        rules = coupon(input, admin)
        if Marketing.coupons == PeizhenMarketing
          inactive = PeizhenCoupons.inactive_period(input, offer)
          rules["inactive"] = inactive if inactive.present?
        end
        rules["points"] = offer.terms&.fetch("points", false) == true unless Points.enabled?
        offer.terms = Marketing.coupons == PeizhenMarketing ? PeizhenCoupons.terms(input, rules) : rules
      else
        raise Denied if offer.category_id && !Catalog.access(admin, "plan").include?(:select)
        offer.category_id = category!("plan", input["category_id"], admin) if input["category_id"].present?
        offer.category_id = nil if input["category_id"].blank?
        offer.terms = if Marketing.plans == PeizhenMarketing
          PeizhenPlans.terms(input, admin, offer)
        else
          plan(input, admin)
        end
      end
    end
    private_class_method :assign_offer

    def change_offer!(offer, input, actor:, confirmation: nil, preview: false)
      kind = offer.kind
      MarketingOffer.transaction(requires_new: true) do
        admin = Marketing.authorize!(kind, actor, :manage)
        Category.synchronize!(shared: true)
        offer.lock! if offer.persisted?
        raise Error, "版本已变化，请刷新" unless offer.lock_version.to_s == input["version"].to_s

        before = offer.persisted? ? offer.attributes : {}
        yield admin
        offer.save!
        subsidy = PeizhenForecast.check!(offer, admin, confirmation, preview: preview, reason: input["reason"]) if preview || offer.enabled?
        audit(kind, "manage", offer, admin, before, offer.attributes, subsidy: subsidy)
        offer
      end
    end

    private_class_method :change_offer!

    def audit(kind, action, record, admin, before, after, subsidy: nil)
      Log.record!(actor: admin, target: record, category: kind, action: "#{kind}.#{action}",
        details: { reason: subsidy&.dig(:reason), version: after["version"] || after["lock_version"],
          before: before.except("created_at", "updated_at"), after: after.except("created_at", "updated_at"), subsidy: subsidy }.compact)
    end

    def integer(value)
      raise Error, "数量和天数请输入正整数" unless value.to_s.match?(/\A[1-9]\d{0,9}\z/)
      Marketing.positive!(value.to_i)
    end

    def cents(value)
      raise Error, "金额请填写元，最多两位小数" unless value.to_s.match?(/\A\d{1,8}(\.\d{1,2})?\z/)
      amount = (value.to_d * 100).to_i
      raise Error, "金额超出范围" if amount > 2_147_483_647
      amount
    end

    def duration(value)
      days = integer(value)
      raise Error, "有效天数不能超过 99999" if days > 99_999
      days
    end

    def category!(kind, id, admin)
      raise Denied unless Catalog.access(admin, kind).include?(:select)
      raise Error, "分类不可用" unless kind && Catalog.tree(kind, admin: admin).options.map(&:last).include?(integer(id))
      id.to_i
    end

    def coupon(input, admin)
      terms = { "discount" => cents(input["discount"]), "minimum" => cents(input["minimum"].presence || 0),
        "scope" => input["scope"], "points" => input["points"] == "1" }
      raise Error, "面额必须大于零" unless terms["discount"].positive?
      case terms["scope"]
      when "items"
        terms["items"] = Catalog.options(admin: admin).verify!(input["items"])
      when "category"
        terms["category_id"] = category!(Catalog.source&.kind, input["category_id"], admin)
        terms["kind"] = Catalog.source.kind
        if Marketing.coupons == PeizhenMarketing && input["enabled"] == "1"
          options = Catalog.options(admin: admin)
          options.verify!(options.search(category_id: terms["category_id"]).map(&:id))
        end
      when "plans"
        ids = Array(input["plans"]).compact_blank.map { |id| integer(id) }.uniq
        raise Error, "请选择可售套餐" unless ids.any? && Marketing.access("plan", admin).include?(:offers) &&
          MarketingOffer.where(id: ids, kind: "plan", enabled: true).count == ids.length
        terms["plans"] = ids
      when "all" then nil
      else raise Error, "请选择适用范围"
      end
      if input["period"] == "fixed"
        first = Date.iso8601(input["start"]).in_time_zone
        last = Date.iso8601(input["finish"]).in_time_zone.tomorrow
        raise Error, "请核对起止日期" unless last > first

        terms.merge("start" => first.iso8601, "end" => last.iso8601)
      elsif input["period"] == "days"
        terms.merge("days" => duration(input["days"]))
      else
        raise Error, "请选择有效期类型"
      end
    rescue Date::Error, TypeError
      raise Error, "请选择有效的起止日期"
    end

    def plan(input, admin)
      options = Catalog.options(admin: admin)
      groups = {}
      input.fetch("groups", {}).each_value do |group|
        next if group["remove"] == "1"
        name = group["title"].to_s.strip
        raise Error, "请填写不重复的组名" if name.blank? || groups.key?(name)
        groups[name] = { "units" => integer(group["units"]), "items" => options.verify!(group["items"]) }
      end
      raise Error, "至少保留一组可兑换项目" if groups.empty?
      activation = input["activation"]
      raise Error, "请选择生效方式" unless activation.in?(%w[purchase first])
      price = cents(input["price"])
      raise Error, "请填写正数售价" unless price.positive?

      { "groups" => groups, "price" => price, "days" => duration(input["days"]), "activation" => activation,
        "activate_days" => (duration(input["activate_days"]) if activation == "first"), "gift" => input["gift"] == "1" }.compact
    end
  end
end
