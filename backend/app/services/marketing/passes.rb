module Marketing
  module Passes
    module_function

    def price(offer:, user:, coupon: nil, use_points: false)
      raise Denied unless Marketing.plans && offer.kind == "plan" && offer.enabled?
      rules = offer.snapshot
      if coupon
        lines = [ { plan: offer.id, cents: rules.fetch("price") } ]
        quote = Coupons.quote(coupon: coupon, user: user, lines: lines)
        raise Error, quote[:error] if quote[:error]
        rules.merge!("coupon_id" => coupon.id, "discount" => quote[:discount])
      end
      due = rules.fetch("price") - rules.fetch("discount", 0)
      return PeizhenPlans.quote(offer, user, rules, due, coupon, use_points) if Marketing.plans == PeizhenMarketing

      rules.merge("due" => due)
    end

    def reserve!(offer:, user:, number:, version:, app: nil, coupon: nil, use_points: false, expected: nil, deadline: nil)
      Marketing.run("plan", "reserve", user: user, number: number, app: app, offer: offer.id, version: version,
        coupon: coupon&.id, use_points: use_points, expected: expected, deadline: deadline) do
        Category.synchronize!(shared: true)
        plan = MarketingOffer.lock.find_by!(id: offer.id, kind: "plan")
        raise Error, "方案已变化，请重新试算" unless version == plan.lock_version
        plan.check_capacity!(user)
        options = Catalog.options
        plan.terms.fetch("groups").each_value { |group| options.verify!(group["items"]) }
        if plan.category_id
          raise Error, "套餐分类不可用" unless Catalog.kinds.key?("plan") && plan.category.active?
        end
        snapshot = price(offer: plan, user: user, coupon: coupon&.reload, use_points: use_points)
        if Marketing.plans == PeizhenMarketing
          PeizhenCheckout.verify!(user, app)
          raise Error, "购卡试算已变更，请重新确认" unless expected == snapshot
          if deadline || snapshot["points"].to_i.positive?
            raise Error, "请核对支付期限" unless deadline.is_a?(Time) && deadline > Time.current
            snapshot["payment_deadline"] = deadline.iso8601(6)
          end
          if snapshot["points"].to_i.positive?
            hold = Points::Ledger.new(user).hold!(key: "card.#{number}", number: number, source: "pass", app: app,
              amount: snapshot["points"], deadline: deadline)
            snapshot["hold_id"] = hold.id
          end
        end
        if coupon
          Coupons.hold!(coupon: coupon, user: user, number: number, lines: [ { plan: plan.id, cents: snapshot.fetch("price") } ])
        end
        { pass_purchase: plan.pass_purchases.create!(number: number, user: user, app: app, snapshot: snapshot, state: "reserved") }
      end.pass_purchase
    end

    def settle!(purchase:, outcome:, cents:, paid_at: nil, receiver: nil)
      raise Pending, "购卡结果未明，继续保留库存" unless outcome.in?(%w[paid closed])
      Marketing.run("plan", "settle", user: purchase.user, number: purchase.number, id: purchase.id, active: false,
        outcome: outcome, cents: cents, paid_at: paid_at) do
        order = PassPurchase.lock.find(purchase.id)
        raise Denied unless order.user_id == purchase.user_id && order.state == "reserved" && order.number == purchase.number
        if order.payment_no && !(receiver.is_a?(PassSales::Payment) && receiver.settling?(order, outcome, cents, paid_at))
          raise Denied, "请按原支付凭证核实购卡款"
        end
        rules = order.snapshot
        if Marketing.plans == PeizhenMarketing && outcome == "paid"
          deadline = rules["payment_deadline"] || MarketingEvent.find_by(kind: "plan", action: "reserve", pass_purchase: order)&.facts&.dig("deadline")
          PeizhenMarketing.check_payment_time!(deadline, paid_at)
        end
        if rules["hold_id"]
          operation = Points::Ledger.new(order.user).settle!(key: "card.settle.#{order.id}",
            hold: PointOperation.find(rules["hold_id"]), outcome: outcome.to_sym, paid_at: paid_at)
        end
        if rules["coupon_id"]
          Coupons.settle!(coupon: Coupon.find(rules["coupon_id"]), user: order.user, number: order.number, outcome: outcome)
        end
        if outcome == "closed"
          raise Error unless cents == 0 && !paid_at
          order.update!(state: "closed")
          next { pass_purchase: order }
        end
        raise Error, "请核对购卡实付" unless cents.is_a?(Integer) && cents == rules.fetch("due", rules["price"]) && paid_at&.between?(order.created_at, Time.current)

        order.update!(state: "paid", paid: cents, paid_at: paid_at)
        card = order.build_pass_card(holder: order.user)
        if rules["activation"] == "first"
          card.activate_by = paid_at + rules["activate_days"].days if rules["activate_days"]
        else
          activate(card, paid_at)
        end
        card.save!
        result = operation ? { spend: operation.id } : {}
        if cents.positive? && Marketing.plans.respond_to?(:purchase_rewards)
          rewards = Marketing.plans.purchase_rewards(order)
          if rewards[:membership]
            Memberships::Account.write(order.user) { |a| a.complete!(number: "card.#{order.id}", kind: "card", cents: cents, app: order.app) }
            result[:membership] = true
          end
          if rewards[:points].to_i.positive?
            grant = Points::Ledger.new(order.user).grant!(key: "card.#{order.id}", source: "pass", number: "card.#{order.id}",
              amount: rewards[:points], app: order.app, remark: "购卡奖励")
            result[:grant] = grant.id
          end
        end
        { pass_purchase: order, pass_card: card, result: result }
      end.pass_card
    end

    def activate(card, time)
      card.activated_at = time
      card.expires_at = time + card.pass_purchase.snapshot["days"].days
    end

    def preview(card:, user:, bucket:, item:, at: Time.current)
      raise Denied unless Marketing.plans && card.holder_id == user.id
      return "该卡已过期、冻结或不可用" unless card.status.in?(%w[active inactive])
      return "不在本组适用范围" unless card.groups.dig(bucket, "items")&.include?(item)
      return "本组可用次数不足" unless card.remaining.fetch(bucket).positive?
      return PeizhenPlans.eligibility(card, bucket, item, at) if Marketing.plans == PeizhenMarketing
      nil
    end

    def hold!(card:, user:, number:, bucket:, item:, beneficiary: user, slot: nil)
      # Other appointments belong to the transient conflict check, never to the pass ledger.
      facts = slot.is_a?(Hash) ? slot.except(:address, :manual_hospital) : slot
      if Marketing.plans == PeizhenMarketing && slot.is_a?(Hash) && slot[:staff].is_a?(Hash) && slot[:staff].key?(:taker_id)
        facts = facts.merge(staff: slot[:staff].slice(:taker_id))
        slot = slot.merge(staff: slot[:staff].merge(buyer_id: user.id))
      end
      Marketing.run("plan", "hold", user: user, number: number, card: card.id, bucket: bucket, item: item,
        others: [ beneficiary.id ], beneficiary: beneficiary.id, slot: facts) do
        locked = PassCard.lock.find(card.id)
        if Marketing.plans == PeizhenMarketing
          raise Error, "请核对预约条件" unless slot.is_a?(Hash) && (slot.keys & %i[redemption now service]).empty?
          Category.synchronize!(shared: true)
          service = Service.lock("FOR SHARE").find_by!(code: item)
          booking = ServiceBooking.check!(service: service, redemption: true, **slot)
        end
        error = preview(card: locked, user: user, bucket: bucket, item: item, at: slot&.fetch(:at) || Time.current)
        raise Error, error if error
        if user.id != beneficiary.id
          raise Denied unless Marketing.plans.respond_to?(:allows_user?) && Marketing.plans.allows_user?(locked, beneficiary)
        end
        entry = locked.pass_entries.create!(user: beneficiary, number: number, kind: "use", state: "held", bucket: bucket, units: 1, item: item)
        result = booking ? { "extra_minutes" => slot.fetch(:overtime_units, 0) * booking["overtime"].to_h["unit_minutes"].to_i } : {}
        { pass_card: locked, pass_entry: entry, result: result }
      end.pass_entry
    end

    def use!(entry:, outcome:, at: nil, actor: nil, reason: nil, staff: nil)
      raise Pending unless outcome.in?(%w[confirmed closed])
      change_entry(entry, "use", outcome, actor: actor, permission: :redeem, at: at, reason: reason) do |card, row|
        result = {}
        if Marketing.plans == PeizhenMarketing
          order = Appointments::Reservation.verify!(row.number, row.user_id, outcome == "closed" ? :release : :paid)
          Appointments::Redemption.verify_use!(order, row, outcome, at) if order
        end
        if outcome == "confirmed"
          raise Error, "核销时间无效" unless at&.between?(row.created_at, Time.current) && (!(card.expires_at || card.activate_by) || at < (card.expires_at || card.activate_by))
          PeizhenPlans.check_start!(row, at, staff) if Marketing.plans == PeizhenMarketing
          unless card.activated_at
            activate(card, at)
            card.save!
          end
          if Marketing.plans.respond_to?(:count_use?) && Marketing.plans.count_use?(row)
            Memberships::Account.write(row.user) { |a| a.complete!(number: "use.#{row.id}", kind: "redemption", cents: 0) }
            result[:progress] = true
          end
        end
        row.update!(state: outcome)
        result
      end
    end

    def return_use!(entry:, actor: nil, reason: nil, review_actor: nil, review: nil)
      change_entry(entry, "return_use", "returned", actor: actor, permission: :refund, reason: reason, reviewer: review_actor) do |card, row|
        raise Denied unless row.kind == "use" && row.state == "confirmed"
        raise Error, "转赠或退款处理中" if card.pass_purchase.state != "paid" || card.gifting? || card.refund_pending?
        if Marketing.plans == PeizhenMarketing
          PeizhenPlans.verify_return!(row, actor, review)
        end
        progress = MarketingEvent.find_by!(pass_entry: row, action: "use").result["progress"] ||
          MarketingEvent.find_by(pass_entry: row, action: "complete")&.result&.fetch("progress")
        if progress
          raise Denied unless review_actor

          refund = "undo.#{row.id}"
          Memberships::Account.write(row.user, actor: review_actor, action: :review) do |a|
            a.request_refund!(number: refund, original: "use.#{row.id}", cents: 0)
            if Marketing.plans == PeizhenMarketing && review.is_a?(Appointments::PassReturnReview)
              review.review_progress!(a, refund)
            else
              proposal = a.suggestion(a.records.find_by!(number: refund))
              a.review!(number: refund, expected: proposal, choice: "recommended", reason: reason)
            end
          end
          Memberships::Account.write(row.user) { |a| a.resolve_refund!(number: refund, outcome: "success", cents: 0) }
        end
        row.update!(state: "returned")
        {}
      end
    end

    def request_refund!(card:, user:, bucket:, units:, cents:, number:, actor: nil, reason: nil)
      Marketing.run("plan", "request_refund", user: user, number: number, actor: actor, permission: :refund, reason: reason,
        card: card.id, bucket: bucket, units: units, cents: cents, others: [ card.holder_id ]) do
        order = PassPurchase.lock.find(card.pass_purchase_id)
        locked = PassCard.lock.find(card.id)
        raise Denied if order.payment_no || order.refund.present?
        raise Denied unless order.user_id == user.id && order.state == "paid" && locked.holder_id == card.holder_id && !locked.gifting?
        if Marketing.plans == PeizhenMarketing
          raise Denied, "转赠已领取，请先由客服核对购买人与持有人" if locked.holder_id != order.user_id && !actor
          PeizhenPlans.check_order_access!(order, actor) if actor
        end
        raise Error, "退款份额超出本组" unless Marketing.positive!(units) <= locked.remaining.fetch(bucket, 0)
        refunds = locked.pass_entries.where(kind: "refund", state: %w[held confirmed])
        available = order.paid - refunds.sum(:cents)
        raise Error, "退款超过剩余实付" unless Marketing.positive!(cents) <= available
        if cents == available && (units != locked.remaining.values.sum || locked.pass_entries.exists?(kind: "use", state: "held"))
          raise Error, "退清前请先核对其余次数和占用"
        end
        raise Denied unless Marketing.plans.respond_to?(:allow_refund?) && Marketing.plans.allow_refund?(order, locked, bucket, units, cents)

        row = locked.pass_entries.create!(user: user, number: number, kind: "refund", bucket: bucket, units: units, cents: cents, state: "held")
        { pass_purchase: order, pass_card: locked, pass_entry: row }
      end.pass_entry
    end

    def resolve_refund!(entry:, outcome:, cents:, responsibility: :user)
      raise Pending unless outcome.in?(%w[success failed])
      change_entry(entry, "refund", outcome, cents: cents, responsibility: responsibility) do |card, row|
        raise Denied if card.pass_purchase.payment_no || card.pass_purchase.refund.present?
        raise Error, "请按原退款份额核对" unless cents.is_a?(Integer) && cents == (outcome == "success" ? row.cents : 0)
        row.update!(state: outcome == "success" ? "confirmed" : "failed")
        if outcome == "success"
          order = card.pass_purchase
          total = card.pass_entries.where(kind: "refund", state: "confirmed").sum(:cents)
          rewards = MarketingEvent.find_by!(action: "settle", pass_purchase: order).result
          if rewards["membership"]
            Memberships::Account.write(order.user) do |a|
              a.request_refund!(number: "refund.#{row.id}", original: "card.#{order.id}", cents: cents)
              a.resolve_refund!(number: "refund.#{row.id}", outcome: "success", cents: cents)
            end
          end
          if rewards["grant"]
            grant = PointOperation.find(rewards["grant"])
            raise Denied unless Marketing.plans.respond_to?(:revoke_points)
            amount = Marketing.plans.revoke_points(order, grant, total - cents, total)
            raise Error, "请核对退卡追回积分" unless amount.is_a?(Integer) && amount.between?(0, grant.amount)
            Points::Ledger.new(order.user).revoke!(key: "pass.refund.#{row.id}", number: "refund.#{row.id}",
              grant: grant, amount: amount, remark: "购卡退款") if amount.positive?
          end
          if total == order.paid
            raise Error, "仍有未处理份额" unless card.remaining.values.sum.zero? && !card.pass_entries.exists?(state: "held")
            if rewards["spend"]
              Points::Ledger.new(order.user).return!(key: "card.return.#{order.id}", spend: PointOperation.find(rewards["spend"]),
                number: row.number, amount: order.snapshot.fetch("points"), responsibility: responsibility, remark: "退卡退分")
            end
            if order.snapshot["coupon_id"] && Marketing.plans.respond_to?(:return_coupon?) && Marketing.plans.return_coupon?(order)
              Coupons.return!(coupon: Coupon.find(order.snapshot["coupon_id"]), user: order.user, number: order.number, refund: row.number, responsibility: responsibility)
            end
            restock = Marketing.plans.respond_to?(:restock?) && Marketing.plans.restock?(order)
            order.update!(state: restock ? "refunded" : "retired")
          end
        end
        {}
      end
    end

    def change_entry(entry, action, outcome, actor: nil, permission: nil, reason: nil, **facts)
      holder = entry.pass_card.holder_id
      Marketing.run("plan", action, user: entry.user, number: entry.number, id: entry.id, outcome: outcome,
        others: [ holder ], actor: actor, permission: permission, reason: reason, active: false, **facts) do
        card = PassCard.lock.find(entry.pass_card_id)
        row = card.pass_entries.lock.find(entry.id)
        raise Denied unless row.user_id == entry.user_id && row.number == entry.number && holder == card.holder_id
        raise Denied unless action == "return_use" || (row.kind == action && row.state == "held")

        result = yield card, row
        { pass_card: card, pass_entry: row, pass_purchase: card.pass_purchase, result: result }
      end
    end

    def extend!(card:, user:, number:, until_time:, actor:, reason:)
      raise Denied unless actor

      Marketing.run("plan", "extend", user: user, number: number, card: card.id, until_time: until_time,
        actor: actor, permission: :extend, reason: reason) do
        row = PassCard.lock.find(card.id)
        raise Denied unless row.holder_id == user.id && !row.gifting? && row.pass_purchase.state == "paid"
        raise Error, "请先处理退款" if row.refund_frozen?
        raise Error, "没有激活期限，无需延期" unless row.expires_at || row.activate_by
        raise Error, "新期限须晚于原期限和当前时间" unless until_time > [ Time.current, row.expires_at || row.activate_by ].max
        PeizhenPlans.check_order_access!(row.pass_purchase, actor) if Marketing.plans == PeizhenMarketing
        field = row.activated_at ? "expires_at" : "activate_by"
        before = row[field]
        row.update!(field => until_time)
        { pass_card: row, result: { before: { field => before.iso8601(6) }, after: { field => row[field].iso8601(6) } } }
      end
    end

    def gift!(card:, user:, number:, deadline:)
      schedule = false
      event = Marketing.run("plan", "gift", user: user, number: number, card: card.id, deadline: deadline) do
        row = PassCard.lock.find(card.id)
        raise Denied unless row.holder_id == user.id && row.pass_purchase.snapshot["gift"] && row.status.in?(%w[active inactive])
        raise Error, "请先处理占用或退款" if row.refund_pending? || row.pass_entries.exists?(state: "held")
        if Marketing.plans == PeizhenMarketing
          raise Denied unless row.pass_purchase.user_id == user.id && !row.activated_at && row.status == "inactive"
          raise Denied if row.pass_entries.where(kind: "use", state: %w[confirmed returned]).exists?
          if row.gift_key
            previous = PassGiftExpiry.current!(row)
            raise Denied unless PassGiftExpiry.call(previous.id)
          end
          schedule = true
          hours = Configuration.current("plan").fetch("gift_hours", 24)
          raise Error, "请核对转赠有效期" if deadline > hours.hours.from_now
        end
        limit = row.expires_at || row.activate_by
        raise Error, "转赠期限无效" unless deadline > Time.current && (!limit || deadline <= limit)
        row.update!(gift_key: number, gift_until: deadline)
        { pass_card: row }
      end
      PassGiftExpiryWorker.enqueue(event.id, deadline) if schedule
      Rails.application.message_verifier(:pass_gift).generate([ card.id, number, user.id ], purpose: :gift, expires_at: deadline)
    end

    def receive!(token:, user:)
      id, number, owner = Rails.application.message_verifier(:pass_gift).verified(token, purpose: :gift)
      raise Denied unless id && owner != user.id
      finish_gift!("receive", id, number, owner, user, others: [ owner ], owner: owner)
    end

    def withdraw!(card:, user:, number:)
      finish_gift!("withdraw", card.id, number, user.id, user)
    end

    def finish_gift!(action, id, number, owner, user, **options)
      expired_id = nil
      Marketing.run("plan", action, user: user, number: number, card: id, **options) do
        row = PassCard.lock.find(id)
        raise Denied unless row.holder_id == owner && row.gift_key == number
        if Marketing.plans == PeizhenMarketing
          gift = PassGiftExpiry.current!(row)
          unless row.gifting?
            expired_id = gift.id
            raise Denied
          end
        elsif action == "receive"
          raise Denied unless row.gifting?
        end
        row.update!(holder: user, gift_key: nil, gift_until: nil)
        { pass_card: row }
      end
    rescue Denied
      # Record expiry outside the failed operation. A re-gift in between
      # has already closed this round and must not be changed.
      PassGiftExpiry.call(expired_id) if expired_id
      raise
    end
    private_class_method :finish_gift!
  end
end
