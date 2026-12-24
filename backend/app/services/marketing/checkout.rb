module Marketing
  # Called with server-verified facts only. Currency is always integer cents.
  module Checkout
    module_function

    def preview(user:, item:, cents:, choice:, coupon: nil, use_points: true, slot: nil, origin: nil)
      raise Denied unless Marketing.checkout && user.persisted?
      Marketing.positive!(cents)
      raise Error, "请选择一种优惠" unless choice.in?(%w[none member coupon])
      result = { "choice" => choice, "discount" => 0, "points" => 0, "offset" => 0 }
      if Marketing.checkout == PeizhenMarketing
        raise Error, "请核对优惠选择" if (choice == "coupon") != coupon.present? || ![ true, false ].include?(use_points)
        result.merge!(PeizhenCheckout.conditions(user, item, cents, slot, origin))
        result["use_points"] = use_points
        result["note"] = "该服务未开启积分抵扣" if use_points && !result.dig("point_rules", "redeem")
      end
      calculate(user: user, item: item, cents: cents, choice: choice, coupon: coupon, use_points: use_points, result: result)
    end

    # Also used after the appointment workflow has checked the complete slot
    # and resolved the original service price. No writes in either quote path.
    def calculate(user:, item:, cents:, choice:, coupon:, use_points:, result:)
      points_allowed = true
      case choice
      when "member"
        raise Denied unless Memberships.enabled?
        result["member"] = Memberships::Account.read(user).benefit(service: item, subtotal: cents)
        result["discount"] = result["member"]["discount"]
        result["note"] = "当前#{Memberships.label}等级、范围或门槛不满足减免条件" if result["discount"].zero?
      when "coupon"
        raise Error, "请选择优惠券" unless coupon
        offer = Coupons.quote(coupon: coupon.reload, user: user, lines: [ { item: item, cents: cents } ])
        return { "error" => offer[:error] } if offer[:error]

        result["coupon_id"] = coupon.id
        result["discount"] = offer[:discount]
        points_allowed = offer[:points]
        result["note"] = "该券不能同时抵扣#{Points.label}" if Points.enabled? && !points_allowed
      end
      due = cents - result["discount"]
      if use_points && points_allowed && Points.enabled?
        available = Points::Book.read(user).available
        units, offset = Marketing.checkout.offset(item, due, available)
        unless units.is_a?(Integer) && offset.is_a?(Integer) && units.between?(0, available) &&
            offset.between?(0, due) && units.zero? == offset.zero?
          raise Error, "请核对积分兑换规则"
        end
        result.merge!("points" => units, "offset" => offset)
      end
      result.merge("payable" => due - result["offset"], "item" => item, "price" => cents)
    end

    def confirm!(user:, number:, expected:, deadline:, coupon: nil, app: nil, **request)
      Marketing.run("checkout", "confirm", user: user, app: app, number: number, request: request, expected: expected, deadline: deadline,
        coupon_id: coupon&.id) do
        raise Error, "请重新试算" unless deadline.is_a?(Time) && deadline > Time.current
        if Marketing.checkout == PeizhenMarketing
          raise Denied unless app && request[:origin] == app.id
          PeizhenCheckout.lock!(user, app, request[:item])
        end
        result = preview(user: user, coupon: coupon, **request)
        raise Error, "优惠已变化，请重新试算" if result["error"] || result != expected
        if result["coupon_id"]
          Coupons.hold!(coupon: coupon, user: user, number: number, lines: [ { item: result["item"], cents: result["price"] } ])
        end
        if result["points"].positive?
          hold = Points::Ledger.new(user).hold!(key: "co.#{number}", number: number, source: "checkout", app: app,
            amount: result["points"], deadline: deadline)
          result["hold_id"] = hold.id
        end
        result["payment_deadline"] = deadline.iso8601(6) if Marketing.checkout == PeizhenMarketing
        { result: result }
      end
    end

    def settle!(user:, number:, outcome:, cents:, paid_at: nil)
      raise Pending unless outcome.in?(%w[paid closed])
      Marketing.run("checkout", "settle", user: user, number: number, outcome: outcome, cents: cents, paid_at: paid_at, active: false) do
        confirmation = MarketingEvent.find_by!(kind: "checkout", action: "confirm", user: user, number: number)
        result = confirmation.result
        if confirmation.facts["order_id"]
          order = Appointments::Reservation.verify!(number, user.id, outcome)
          raise Pending unless order&.id == confirmation.facts["order_id"]
          raise Pending if outcome == "paid" && order.payment_status == "paid" && order.paid_at != paid_at
        end
        raise Error, "实付金额不匹配" unless cents.is_a?(Integer) && cents == (outcome == "paid" ? result["payable"] : 0)
        if outcome == "paid"
          # WeChat reports whole seconds. Only a verified original payment
          # can fall in the same second as the local subsecond reservation.
          earliest = order&.payment_no ? confirmation.created_at.floor : confirmation.created_at
          raise Error, "请核实结清时间" unless paid_at.is_a?(Time) && paid_at.between?(earliest, Time.current)
          if Marketing.checkout == PeizhenMarketing
            PeizhenMarketing.check_payment_time!(result["payment_deadline"] || confirmation.facts["deadline"], paid_at)
          end
        elsif paid_at
          raise Error, "关单与付款信息冲突"
        end
        if result["coupon_id"]
          Coupons.settle!(coupon: Coupon.find(result["coupon_id"]), user: user, number: number, outcome: outcome)
        end
        if result["hold_id"]
          op = Points::Ledger.new(user).settle!(key: "settle.#{confirmation.id}", hold: PointOperation.find(result["hold_id"]),
            outcome: outcome.to_sym, paid_at: paid_at)
        end
        { result: { "operation" => op&.id, "paid" => outcome == "paid" } }
      end
    end

    def refund!(user:, number:, refund:, outcome:, cents:, responsibility:)
      raise Pending unless outcome.in?(%w[success failed])
      Marketing.run("checkout", "refund", user: user, number: refund, original: number, outcome: outcome, cents: cents,
        responsibility: responsibility, active: false) do
        events = MarketingEvent.where(kind: "checkout", user: user)
        paid = events.find_by!(action: "settle", number: number)
        raise Denied unless paid.result["paid"]
        if outcome == "failed"
          raise Error unless cents == 0
          next { result: { refunded: 0 } }
        end
        PeizhenCheckout.verify_return!(user, number, responsibility, cents) if Marketing.checkout == PeizhenMarketing
        terms = events.find_by!(action: "confirm", number: number).result
        prior = events.where(action: "refund").where("facts ->> 'original' = ?", number).sum("(result ->> 'refunded')::bigint").to_i
        if terms["payable"].zero? && Marketing.checkout == PeizhenMarketing
          raise Error, "零元撤销只能按原单处理一次" unless cents == 0 && !events.where(action: "refund").where("facts ->> 'original' = ? AND facts ->> 'outcome' = 'success'", number).exists?
          total = 0
        else
          total = prior + Marketing.positive!(cents)
        end
        raise Error, "超过原单实付" if total > terms["payable"]
        policy = Marketing.checkout
        raise Denied unless policy.respond_to?(:refund)
        points, give_back = policy.refund(terms, prior, total)
        raise Error, "退分规则无效" unless points.is_a?(Integer) && points.between?(0, terms["points"])
        if points.positive?
          Points::Ledger.new(user).return!(key: "checkout.return.#{paid.id}.#{total}", spend: PointOperation.find(paid.result.fetch("operation")),
            number: refund, amount: points, responsibility: responsibility, remark: "原单退款")
        end
        if give_back && terms["coupon_id"]
          Coupons.return!(coupon: Coupon.find(terms["coupon_id"]), user: user, number: number, refund: refund, responsibility: responsibility)
        end
        PeizhenCheckout.reverse!(user, number, terms, refund, cents, total) if policy == PeizhenMarketing
        { result: { refunded: cents, points: points } }
      end
    end
  end
end
