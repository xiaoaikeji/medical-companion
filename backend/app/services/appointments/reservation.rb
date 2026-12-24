module Appointments
  # Reads committed order facts only. This boundary neither closes an order
  # nor claims that a payment succeeded, and it never creates an invitation.
  module Reservation
    module_function

    def hold(start, minutes)
      { "status" => "held", "start_at" => start.iso8601, "end_at" => (start + minutes.minutes).iso8601 }
    end

    def verify!(number, user_id, outcome)
      order = Order.where.not(checkout: nil).lock.find_by(order_no: number, user_id: user_id)
      return unless order

      case outcome.to_s
      when "closed"
        return order if order.status == "cancelled" && order.payment_status == "closed" && order.paid.zero?
      when "release"
        return order if order.status == "cancelled" && order.payment_status.in?(%w[covered closed]) && order.paid.zero? &&
          order.checkout["choice"] == "card" && !order.fulfillment["started_at"] && order.details["unfulfilled"]
      when "paid"
        return order if order.payment_status == "paid" && order.paid_at && order.paid == order.payable
        return order if order.payment_status == "covered" && order.payable.zero?
      end
      raise Marketing::Pending, "请先核实原单结清或未付关单结果，继续保留占用"
    end

    def sync!(id)
      Order.transaction do
        order = Order.lock.find(id)
        assignment = order.details.fetch("assignment")
        hold = assignment["hold"]
        next unless hold && order.checkout
        next hold["status"] unless hold["status"] == "held"

        person = assignment.dig("coordination", "taker_id") || assignment["requested_taker_id"]
        Taker.lock.find(person)
        if order.status == "cancelled"
          verify!(order.order_no, order.user_id, :closed)
          status = "released"
        else
          verify!(order.order_no, order.user_id, :paid)
          unless order.taker_id == person && assignment["status"].in?(%w[invited accepted]) &&
              order.status.in?(%w[pending_confirmation scheduled])
            raise Marketing::Pending, "待原单复核并发出有效邀请，继续保留时段"
          end
          status = "converted"
        end
        data = order.details.deep_dup
        data["assignment"]["hold"]["status"] = status
        order.update!(details: data)
        status
      end
    end
  end
end
