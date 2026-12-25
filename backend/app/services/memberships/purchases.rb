module Memberships
  module Purchases
    def purchasable?(item)
      item["enabled"] && item["plan"].present? && item["rank"] > level["rank"]
    end

    def quote(code)
      item = rules.level(code)
      raise Conflict, "该等级当前不可购买，请重新核对" unless purchasable?(item)

      credit = 0
      if rules.mode == "difference" && current["source"] == "paid"
        original = records.find_by!(number: current["purchase"])
        raise Conflict, "请核对原购买资格" unless original.active_purchase?

        credit = [ item["price"], original.net + original.data.fetch("credit") ].min
      end
      { "target" => code, "title" => item["name"], "plan" => item["plan"], "mode" => rules.mode,
        "price" => item["price"], "credit" => credit, "due" => item["price"] - credit, "revision" => revision }
    end

    def confirm!(number:, offer:, app:)
      raise Denied unless app&.persisted? && UserApp.for_app(app).exists?(user_id: user.id)
      raise Error, "请先核对本人报价" unless offer.is_a?(Hash)

      facts = { "offer" => offer, "appid" => app.appid }
      once("confirm", number, facts) do
        raise Conflict, "请先核实在途升级或会费退款" if records.where(kind: "purchase", state: %w[created paying]).exists? ||
          records.where(kind: "refund", state: %w[pending approved], parent_id: records.where(kind: "purchase")).exists?
        raise Conflict, "价格或资格已变化，请重新确认" unless offer == quote(offer["target"])

        zero = offer["due"].zero?
        records.create!(number: number, kind: "purchase", state: zero ? "active" : "created", cents: offer["due"],
          data: offer.merge("previous" => current, "appid" => app.appid, "covered" => zero))
        qualification(rules.level(offer["target"]), "paid", number) if zero
      end
    end

    def prepare!(number:)
      ensure_writer!
      order = records.find_by!(number: number, kind: "purchase")
      raise Denied if order.fee_purchase? && !is_a?(MembershipFees::Account)
      raise Conflict, "请先核实支付状态" unless order.state.in?(%w[created paying]) && order.cents.positive?
      raise Conflict, "价格或资格已变化，请重新确认" unless valid_offer?(order)

      order.update!(state: "paying") if order.state == "created"
      order.cents
    end

    # Called only by a trusted payment adapter after matching account, amount and receipt.
    def settle!(number:, outcome:, cents:)
      amount!(cents)
      raise Conflict, "支付结果未明，请查原交易" unless outcome.in?(%w[paid closed])

      once("settle", number, { "outcome" => outcome, "cents" => cents }) do
        order = records.find_by!(number: number, kind: "purchase")
        raise Denied if order.fee_purchase? && !is_a?(MembershipFees::Account)
        raise Conflict, "支付状态不符" unless order.state.in?(%w[created paying])
        if outcome == "closed"
          raise Error, "关单金额不符" unless cents.zero?

          order.update!(state: "closed")
          next
        end
        raise Conflict, "请核对实付及交易状态" unless order.state == "paying" && order.cents == cents
        unless valid_offer?(order)
          order.update!(state: "reconcile")
          next
        end
        order.update!(state: "active")
        qualification(rules.level(order.data["target"]), "paid", number)
      end
    end

    private

    def valid_offer?(order)
      quote(order.data["target"]) == order.data.except("previous", "appid", "covered")
    rescue Conflict
      false
    end
  end
end
