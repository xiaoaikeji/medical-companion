module Appointments
  class OvertimeRefundReceipt < RefundReceipt
    def self.kind = "overtime"
    def self.orders = Order.supplements

    def self.parent(row)
      Order.appointments.lock.find_by!(id: row.parent_order_id, user_id: row.user_id, patient_id: row.patient_id, app_id: row.app_id)
    end

    def self.record!(row, item, event)
      if item["issue"] && item["status"].in?(%w[succeeded failed]) && row.details.dig("commission", "status") == "pending"
        row.details["commission"]["status"] = "paused"
        row.details["paused_for_extra_refund"] = true
        row.save!
      end
      Overtime.record!(parent(row), "extra_#{event}", row: row, refund: item)
    end

    # A late verified receipt still belongs to the original payment if the
    # worker, dispute, approval authority or settlement has since changed.
    def initialize(order, number)
      @order, @number = order, number
      @item = order.overtime_refunds.find { |r| r["refund_no"] == number }
      basis = @item&.fetch("review", nil)
      raise Payments::InvalidResult unless order.supplement? && basis && order.payment_status == "paid" &&
        order.checkout["parent_id"] == order.parent_order_id && order.checkout["choice"] == "overtime" &&
        @item["decision"] == "manual" && @item.dig("approval", "method") == "manual" && @item["reviewed_at"] &&
        @item.dig("approval", "approved_at") == @item["reviewed_at"] && @item["applicant_id"] == order.user_id &&
        @item["transaction_no"] == order.payment["transaction_no"] && @item["payment_no"] == order.payment_no &&
        @item["amount_cents"] == @item.dig("approval", "actions", "amount_cents") &&
        basis.values_at("parent_id", "refund_no", "order_no", "payment_no", "user_id", "app_id") ==
          [ order.parent_order_id, number, order.order_no, order.payment_no, order.user_id, order.app_id ] &&
        basis.dig("cash", "paid_cents") == order.paid && basis.dig("cash", "usage").in?(%w[unused partial full])
      @parent = self.class.parent(order)
      @terminal = @item["status"].in?(%w[succeeded failed])
    end

    def attempt!
      unless @item["status"] == "approved" && !@item["attempted"] && !@item["channel_refund_no"] &&
          @item["issue"].in?([ nil, "blocked" ])
        raise Payments::InvalidResult
      end
      OvertimeRefundReview.verify_approval!(@parent, @order, @item)
      @item["dispatch_basis"] = restoration.fingerprint
      mark_attempt!
    end

    private

    def restoration = OvertimeRefundRestoration.new(@parent, @order, @item)
    def restore! = restoration.apply!

    def persist!(event)
      if @order.changed?
        if @item["status"].in?(%w[succeeded failed])
          # Later evidence can resolve a discrepancy, not a second refund.
          event = @terminal ? "refund_checked" : "refund_#{@item.fetch('status')}"
          restoration.release!
        end
        @order.save!
        self.class.record!(@order, @item, event)
      end
      true
    end
  end
end
