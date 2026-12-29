class AccountCancellationCheck
  module Orders
    private

    def buyer_orders
      scope = Order.where(user_id: @user.id)
      # Project a supplement back to its own buyer's original public number.
      scope.select(:id, :user_id, :order_no, :status, :payment_status, :paid, :refunded, :refund_status, :refund,
        :details, :payment, :payment_no, :paid_at, :payable).find_in_batches(order: :desc) do |batch|
        parents = batch.filter_map { |row| row.parent_order_id if row.supplement? }
        numbers = scope.appointments.where(id: parents.grep(Integer)).pluck(:id, :order_no).to_h
        batch.each do |row|
          inspect_group(:order_review) do
            number = row.supplement? ? numbers.fetch(row.parent_order_id) : row.order_no
            issue(:buyer_orders, number: number) unless row.status.in?(%w[completed cancelled])
            if row.payment_review? || row.details["extension_state"] == "review"
              issue(:payment_review, :review, number: number)
            end
            if row.details["overtime_problem"].present? || row.details["completion_retry"] || row.details.dig("benefits", "state") == "pending" ||
                amount!(row.details.dig("fulfillment", "termination", "refund_target") || 0) > row.refunded ||
                amount!(row.details.dig("extra_review", "refund_due") || 0) > row.refunded
              issue(:order_review, :review, number: number)
            end
            check_refunds(row, number)
            open_cases(row.details, number)
          end
        end
      end
    end

    def staff_orders
      # A changed or disabled staff profile does not move an old obligation
      # to its new holder. Never return someone else's booking identifiers.
      id = @user.id
      related = Order.appointments.where(<<~SQL, id: id.to_s, owner: id)
        details#>>'{assignment,taker_user_id}' = :id OR details#>>'{cancellation,taker_user_id}' = :id OR
        details#>>'{assignment,coordination,taker_user_id}' = :id OR
        taker_id IN (SELECT id FROM takers WHERE user_id = :owner)
      SQL
      related.select(:id, :status, :details, :checkout).find_each do |row|
        inspect_group(:order_review) do
          assignment = row.assignment
          raise Uncertain unless assignment.is_a?(Hash) && row.cancellation.is_a?(Hash) && row.fulfillment.is_a?(Hash)
          if row.status == "cancelled" && row.cancellation["taker_user_id"] == id
            claim = row.compensation
            if claim
              raise Uncertain unless claim.is_a?(Hash) && claim["user_id"] == id && Appointments::Compensation::STATES.key?(claim["status"])
              issue(:compensation_pending) if claim["status"] == "pending"
            end
          end
          owner = assignment["taker_user_id"]
          if owner == id || row.cancellation["taker_user_id"] == id
            open_cases(row.details, nil)
          end
          next if row.status.in?(%w[completed cancelled])
          if owner == id && assignment["status"].in?(%w[invited accepted])
            issue(:staff_orders)
          elsif !owner && (assignment.dig("coordination", "taker_user_id") == id || row.checkout&.fetch("worker_user_id", nil) == id)
            issue(:staff_orders) unless assignment["status"].in?(%w[withdrawn declined])
          elsif !owner || owner.to_s == id.to_s
            issue(:order_review, :review)
          end
        end
      end
    end

    def open_cases(details, number)
      records = %w[complaints risks disputes].flat_map do |key|
        raw = details.fetch(key, [])
        raw = raw.key?("submitted_at") ? [ raw ] : raw.values if raw.is_a?(Hash)
        raise Uncertain unless raw.is_a?(Array)
        raw
      end
      controls = details.fetch("review_controls", {})
      raise Uncertain unless controls.is_a?(Hash)
      controls.each_value do |review|
        raise Uncertain unless review.is_a?(Hash) && review.fetch("appeals", {}).is_a?(Hash)
        records << review["follow_up"] if review["follow_up"]
        records.concat(review.fetch("appeals", {}).values)
      end
      return if records.empty?
      raise Uncertain unless records.all?(Hash)
      open = records.reject { |item| item["closed_at"] || item["withdrawn_at"] || item["status"].in?(%w[closed withdrawn rejected success succeeded failed cancelled]) }
      raise Uncertain if open.any? { |item| !item["submitted_at"] && !item["status"].in?(%w[pending processing]) }
      issue(:case_pending, number: number) if open.any?
    end

    def check_refunds(row, number = nil)
      raise Uncertain unless row.refund.is_a?(Hash) && row.refund_items.is_a?(Array)
      raw = row.refund_items
      items = raw.dup
      pending = row.refund_status == "processing"
      review = !Order::REFUNDS.key?(row.refund_status) || (row.refunded.positive? && raw.empty?)
      if row.is_a?(Order)
        [ row.details.dig("refund", "items"), row.pass_returns, row.benefit_reviews ].compact.each do |group|
          raise Uncertain unless group.is_a?(Array)
          items.concat(group)
        end
        unfulfilled = row.details.fetch("unfulfilled", {})
        raise Uncertain unless unfulfilled.is_a?(Hash)
        amount!(unfulfilled["refund_due"]) if unfulfilled.key?("refund_due")
        pending ||= row.cash_refund_pending?
        review ||= row.payment_status == "covered" && unfulfilled["benefits_pending"]
        review ||= row.cancellation.present? && row.cancellation["party"] == "unknown"
        review ||= row.details.dig("level_review", "state") == "pending" && items.empty?
        if row.payment_status == "paid" && (raw.any? || row.refunded.positive?)
          check = Appointments::RefundBalance.new(row).reconcile(allow_pending: true)
          review ||= check.in?(%w[payment records])
        end
      end
      raise Uncertain unless items.all?(Hash)
      review ||= raw.any? { |item| !cash_result?(row, item) }
      items.each do |item|
        status = item["status"]
        pending ||= status.in?(Appointments::RefundBalance::OPEN)
        review ||= item["issue"].present? || item["follow_up"].present? || status == "unknown"
        if status == "failed"
          follow = raw.select { |entry| item["refund_no"].present? && entry["previous_refund_no"] == item["refund_no"] }
          review ||= !item["verified_at"] || !follow.one? || follow.first["kind"] != item["kind"] ||
            !follow.first["status"].in?(Appointments::RefundBalance::OPEN + [ "succeeded" ])
        elsif !status.in?(Appointments::RefundBalance::OPEN + Appointments::RefundBalance::TERMINAL)
          review = true
        end
      end
      issue(:refund_pending, number: number) if pending
      issue(:refund_review, :review, number: number) if review
    end

    # A stored terminal label is not a receipt. Verify the same public outcome
    # evidence as the buyer's refund history, without attempting a channel query.
    def cash_result?(row, item)
      return true unless item["status"].in?(%w[failed succeeded])
      if !row.is_a?(Order) && row.payable == 0
        return item["status"] == "succeeded" && !item["attempted"] && !row.payment_no && row.payment.empty? &&
          item["reviewed_at"].present? && item.dig("approval", "approved_at") == item["reviewed_at"] &&
          (row.is_a?(MembershipRecord) ? row.state == "ended" && row.fee["voided_at"] : row.state == "retired" && item["resolved_at"])
      end
      amount, cash, channel = item.values_at("amount_cents", "payer_refund_cents", "channel_refund_no")
      return false unless row.paid.is_a?(Integer) && amount.is_a?(Integer) && amount.between?(1, row.paid) &&
        item["attempted"] == true && item["verified_at"].present? && item.dig("approval", "actions", "amount_cents") == amount &&
        channel.is_a?(String) && Payments::PROVIDER_NUMBER.match?(channel) && item["payment_no"] == row.payment_no &&
        item["transaction_no"] == row.payment["transaction_no"] && row.payment_no.present?
      if item["status"] == "succeeded"
        item["channel_state"] == "SUCCESS" && !item["failure_reason"] &&
          cash.is_a?(Integer) && cash.between?(0, amount) && amount <= row.refunded
      else
        item["channel_state"] == "CLOSED" && item["failure_reason"].present? && !item["refunded_at"] && cash.in?([ nil, 0 ])
      end
    end
  end
end
