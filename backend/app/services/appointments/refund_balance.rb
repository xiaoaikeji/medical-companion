module Appointments
  # Read the original payment and every reservation under the order lock.
  # Only post-service intake can reserve the remainder before an earlier result.
  class RefundBalance
    OPEN = %w[requested approved processing unknown pending].freeze
    TERMINAL = %w[succeeded rejected failed].freeze

    attr_reader :available, :reserved

    def initialize(order)
      @order = order
      @items = order.refund_items
    end

    def reconcile(current = nil, allow_pending: false)
      p = @order.payment
      return "payment" unless @order.payment_status == "paid" && !@order.payment_review? && !p["issue"] &&
        @order.payment_no && p["transaction_no"] && p["paid_cents"] == @order.paid && @order.paid == @order.payable &&
        p["paid_at"].is_a?(String) && Time.iso8601(p["paid_at"]) == @order.paid_at && p["channel"] == "wechat"
      return "records" unless @items.all? { |item| item.is_a?(Hash) }
      return "records" if @order.details.dig("refund", "items").present? || @items.pluck("refund_no").uniq.size != @items.size

      paid_back = 0
      @reserved = 0
      @items.each do |item|
        return "records" unless item["payment_no"] == @order.payment_no && item["refund_no"].to_s.match?(/\A\d{20}\z/) &&
          item["amount_cents"].is_a?(Integer) && item["amount_cents"].positive? && (OPEN + TERMINAL).include?(item["status"])
        return "records" if item["transaction_no"] && item["transaction_no"] != p["transaction_no"]
        cash = item["payer_refund_cents"]
        return "records" unless cash.nil? || (cash.is_a?(Integer) && cash.between?(0, item["amount_cents"]))
        if allow_pending
          return "records" if item["kind"] == "service" && (item["applicant_id"] != @order.user_id ||
            item["transaction_no"] != p["transaction_no"])
          return "records" if item["status"].in?(%w[rejected failed]) && (item["refunded_at"] || item["payer_refund_cents"].to_i.positive?)
        end
        next if item == current
        unknown = allow_pending && item["status"].in?(%w[processing unknown]) && item["issue"] == "unknown"
        return "records" if (item["issue"] && !unknown) || item["follow_up"].present?
        paid_back += item["amount_cents"] if item["status"] == "succeeded"
        @reserved += item["amount_cents"] if OPEN.include?(item["status"])
      end
      return "records" if allow_pending && foreign_numbers?
      return "records" unless @order.refunded == paid_back && paid_back + @reserved <= @order.paid
      @available = @order.paid - paid_back - @reserved
      if @reserved.positive?
        return "pending" unless allow_pending
        return "records" unless @order.refund_status == "processing"
        return "refunded" if @available.zero?
        return
      end
      expected = if paid_back == @order.paid
        "full"
      elsif paid_back.positive?
        "partial"
      else
        "none"
      end
      return "records" unless current || @order.refund_status == expected
      "refunded" if @available.zero?
    rescue ArgumentError, TypeError
      "records"
    end

    def verify_queue!(item, basis)
      earlier = basis.fetch("prior").select { |v| v["status"] == "approved" }.pluck("refund_no")
      waiting = @order.refund_items.excluding(item).any? do |row|
        row["status"].in?(%w[unknown processing pending]) ||
          (earlier.include?(row["refund_no"]) && row["status"] == "approved")
      end
      raise Payments::Unavailable, "请先核实前笔退款结果" if waiting
      basis["prior"].each do |fact|
        current = @order.refund_items.find { |r| r["refund_no"] == fact["refund_no"] }
        unless current && (fact["status"] == "requested" ||
            (fact["amount_cents"] == current["amount_cents"] &&
              (fact["status"] == current["status"] || (fact["status"] == "approved" && current["status"].in?(%w[failed succeeded])))))
          raise Catalog::Error, "先前的退款记录已变化"
        end
      end
    end

    def verify_receipt!
      p = @order.payment
      source = @order.source
      apps = App.where(id: [ @order.app_id, p["app_id"] ]).order(:id).lock("FOR SHARE").index_by(&:id)
      origin = apps[@order.app_id]
      merchant = apps[p["app_id"]]
      unless origin && merchant && origin.provider == "wechat" && source["appid"] == origin.appid &&
          source["platform"] == origin.provider && merchant.appid == p["appid"] && merchant.provider == "wechat" &&
          UserApp.for_app(origin).lock("FOR SHARE").find_by(user_id: @order.user_id) &&
          UserApp.for_app(merchant).lock("FOR SHARE").find_by(id: p["identity_id"], user_id: @order.user_id, openid: p["payer_id"]) &&
          p["version"].in?(%w[v2 v3]) && %w[mch_id config_ref transaction_no].all? { |key| p[key].present? } &&
          p["trade_state"] == "SUCCESS" && p["prepay_attempted"] == true && !p["closed_at"] && @order.payment_no&.match?(Payments::NUMBER)
        raise Catalog::Error, "请核对下单来源、原付款账号与渠道凭据"
      end
    end

    def unique_number?(item)
      Order.where("refund->'items' @> :key::jsonb OR details#>'{refund,items}' @> :key::jsonb",
        key: [ { refund_no: item["refund_no"] } ].to_json).count == 1
    end

    def number!
      5.times do
        number = Payments.generate_number
        Order.connection.execute(Order.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", "refund:#{number}" ]))
        used = Order.where("refund->'items' @> :key::jsonb OR details#>'{refund,items}' @> :key::jsonb",
          key: [ { refund_no: number } ].to_json)
        next if MembershipRecord.exists?(number: number) || MembershipRecord.fees.where("refund->'items' @> ?::jsonb", [ { refund_no: number } ].to_json).exists?
        return number unless used.exists? || PassPurchase.where("refund->'items' @> ?::jsonb", [ { refund_no: number } ].to_json).exists?
      end
      raise Catalog::Error, "退款编号冲突，请重试"
    end

    private

    def foreign_numbers?
      return false if @items.empty?

      keys = @items.map { |item| [ { refund_no: item.fetch("refund_no") } ].to_json }
      Order.where.not(id: @order.id).where(<<~SQL.squish, keys: keys).exists?
        refund->'items' @> ANY(ARRAY[:keys]::jsonb[]) OR
        details#>'{refund,items}' @> ANY(ARRAY[:keys]::jsonb[])
      SQL
    end
  end
end
