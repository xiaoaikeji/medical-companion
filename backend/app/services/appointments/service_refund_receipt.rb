module Appointments
  class ServiceRefundReceipt < RefundReceipt
    def self.kind = "service"

    # Receipt binding uses the immutable original, never today's eligibility.
    # A change after dispatch must not discard the provider's confirmed cash.
    def initialize(order, number)
      @order, @number = order, number
      @item = order.service_refunds.find { |row| row["refund_no"] == number }
      basis = @item&.fetch("review", nil)
      raise Payments::InvalidResult unless basis && !order.supplement? && order.payment_status == "paid" &&
        @item["decision"] == "manual" && @item.dig("approval", "method") == "manual" &&
        @item["applicant_id"] == order.user_id && @item["transaction_no"] == order.payment["transaction_no"] &&
        @item["payment_no"] == order.payment_no && @item["amount_cents"] == @item.dig("approval", "actions", "amount_cents") &&
        @item["reviewed_at"] && @item.dig("approval", "approved_at") == @item["reviewed_at"] &&
        basis.values_at("refund_no", "order_no", "payment_no", "user_id", "app_id") ==
          [ number, order.order_no, order.payment_no, order.user_id, order.app_id ] &&
        basis.dig("cash", "paid_cents") == order.paid && basis.dig("service", "started_at")
    end

    def attempt!
      unless @item["status"] == "approved" && !@item["attempted"] && !@item["channel_refund_no"] &&
          @item["issue"].in?([ nil, "blocked" ])
        raise Payments::InvalidResult
      end
      ServiceRefundReview.verify_approval!(@order, @item)
      mark_attempt!
    end

    private

    def restore!
      ServiceRefundRestoration.new(@order, @item).apply!
    end

    def persist!(event)
      changed = @order.changed?
      super
      if changed && @item["status"].in?(%w[succeeded failed])
        Completion.recheck!(@order.id, review_only: true)
      end
      true
    end
  end
end
