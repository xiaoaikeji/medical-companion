module Api
  module MiniProgram
    class PurchaseRefundsController < BaseController
      wrap_parameters false

      class InvalidRefund < StandardError; end

      def fees
        return head :not_found unless Memberships.policy == PeizhenMemberships
        render_history(MembershipFees::Request, MembershipRecord.fees, BusinessNumber::FORMAT)
      end

      def passes
        return head :not_found unless Marketing.plans == PeizhenMarketing
        render_history(PassSales::Request, PassPurchase.where.not(app_id: nil), PassPurchasesController::NUMBER_PATTERN)
      end

      private

      def render_history(flow, purchases, format)
        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "退款进度查询参数无效")
        end
        id = Directory.id(request.path_parameters[:id])
        return head :not_found unless id && id <= AccountPagination::MAX_SAFE_INTEGER

        payload = ApplicationRecord.uncached do
          ApplicationRecord.transaction do
            protect_fee_settings!(purchases, id) if flow == MembershipFees::Request
            session = Patients::Session.new(app: @app, token: session_token)
            entries = flow.history(session, id)
            # Re-read only this purchase while the service's locks still hold.
            row = purchases.where(user_id: @user.id).find(id)
            raise InvalidRefund unless row.number.is_a?(String) && format.match?(row.number)

            { id: id, number: row.number, items: project(row, entries, flow) }
          end
        end
        render json: payload
      rescue Patients::Denied, Memberships::Denied, Marketing::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidRefund, Catalog::Error, Payments::DeliveryError, Memberships::Error, KeyError, TypeError, ArgumentError
        render_error(:conflict, "refund_mismatch", "退款记录待核实，请稍后重试")
      end

      # MembershipFees::Account.owner calls Account.write, which seeds absent
      # settings. Keep that row present until the history read ends. Follow the
      # original app, binding, buyer, settings order, only for the fee path.
      def protect_fee_settings!(purchases, id)
        with_current_user do
          raise Patients::Denied unless purchases.exists?(user_id: @user.id, id: id)
          raise InvalidRefund unless Setting.where(key: "membership").lock("FOR KEY SHARE").pick(:id)
        end
      end

      def project(row, entries, flow)
        records = row.refund_items
        raise InvalidRefund unless records.is_a?(Array) && records.all?(Hash) && records.size == entries.size
        return [] if records.empty?

        fee = row.is_a?(MembershipRecord)
        zero = row.paid == 0
        expected = if fee
          zero ? "fee_exit" : "fee"
        else
          zero ? "pass_benefit" : "pass"
        end
        by_number = records.index_by { |item| item["refund_no"] }
        raise InvalidRefund unless by_number.size == records.size
        records.each do |item|
          raise Patients::Denied unless item["applicant_id"] == row.user_id && item["payment_no"] == row.payment_no &&
            item["transaction_no"] == row.payment["transaction_no"] && flow.note(row, item).present?
        end
        verified = !zero && verified_payment?(row)
        entries.map do |entry|
          kind, key, state, time, amount = entry.values_at("kind", "refund_no", "status", "requested_at", "requested_cents")
          item = by_number.fetch(key)
          raise InvalidRefund unless kind == expected && key.is_a?(String) && key.present? && time.is_a?(String)
          raise InvalidRefund unless amount.nil? || (!zero && amount.is_a?(Integer) && amount.between?(1, AccountPagination::MAX_SAFE_INTEGER))
          raise InvalidRefund unless PassSales::Plan::STATES.key?(state)

          status = zero ? benefit_status(row, item, state) : cash_status(row, item, state, verified)
          { kind: kind, status: status, requested_at: Time.iso8601(time).utc.iso8601(3), requested_cents: amount }
        end
      end

      def verified_payment?(row)
        payment = row.payment
        return false unless row.paid.is_a?(Integer) && row.paid.positive? && row.paid == row.payable &&
          row.payment_no.is_a?(String) && Payments::NUMBER.match?(row.payment_no) && !payment["issue"] &&
          payment["transaction_no"].is_a?(String) && Payments::PROVIDER_NUMBER.match?(payment["transaction_no"]) &&
          payment.values_at("verified", "trade_state", "app_id", "paid_cents") == [ true, "SUCCESS", row.app_id, row.paid ]
        # The fee ledger keeps a separate child receipt per application.
        MembershipFees::Plan.new(row, nil).verify_history! if row.is_a?(MembershipRecord)
        amounts = row.refund_items.filter_map { |i| i["amount_cents"] if i["status"] == "succeeded" }
        amounts.all? { |v| v.is_a?(Integer) && v.positive? } && amounts.sum == row.refunded && row.refunded <= row.paid
      rescue Catalog::Error
        false
      end

      def cash_status(row, item, state, verified)
        return "unknown" unless verified && !item["issue"] && Payments::NUMBER.match?(item["refund_no"])
        return state unless state.in?(%w[succeeded failed])

        amount, cash, channel = item.values_at("amount_cents", "payer_refund_cents", "channel_refund_no")
        return "unknown" unless item["attempted"] == true && item["verified_at"].present? && item["resolved_at"].present? &&
          channel.is_a?(String) && Payments::PROVIDER_NUMBER.match?(channel) && amount.is_a?(Integer) && amount.between?(1, row.paid) &&
          item.dig("approval", "actions", "amount_cents") == amount && item.dig("review", "order_no") == row.number &&
          item.dig("review", "user_id") == row.user_id

        if state == "succeeded"
          return state if item["channel_state"] == "SUCCESS" && !item["failure_reason"] && cash.is_a?(Integer) && cash.between?(0, amount)
        elsif item["channel_state"] == "CLOSED" && item["failure_reason"].present? && !item["refunded_at"] && cash.in?([ nil, 0 ])
          return state
        end
        "unknown"
      end

      def benefit_status(row, item, state)
        return "unknown" unless row.payable == 0 && row.payment_no.nil? && row.payment.empty? && !item["issue"] &&
          !item["attempted"] && !item["amount_cents"] && !item["payer_refund_cents"]
        return state if state.in?(%w[requested rejected])

        plan = item.dig("approval", "actions")
        return "unknown" unless state == "succeeded" && plan.is_a?(Hash) && item["reviewed_at"].present? && item.dig("approval", "approved_at") == item["reviewed_at"] &&
          item.dig("review", "order_no") == row.number && item.dig("review", "user_id") == row.user_id &&
          item["follow_up"].is_a?(Hash)

        if item["kind"] == "fee_exit"
          return "unknown" unless plan["intent"] == "end" && row.data["covered"] && row.fee["applied_at"]
          return "pending" if item["follow_up"]["level"].present?
          return "succeeded" if row.state == "ended" && row.fee["voided_at"] && item["effect"].is_a?(Hash) &&
            item["effect"]["level"].present? && MembershipEvent.exists?(user_id: row.user_id, number: item["refund_no"], action: "refund")
        elsif row.state == "retired" && item["card_action"] == "void" && item["verified_at"] && item["resolved_at"]
          points = plan["return_points"].is_a?(Integer) && plan["return_points"].positive?
          coupon = plan["coupon_action"].in?(%w[return reissue])
          return "pending" if (points && item["follow_up"]["points"].present?) || (coupon && item["follow_up"]["coupon"].present?)
          return "unknown" if item["follow_up"].present? || (points && !item.dig("applied", "points", "operation_id"))
          return "unknown" if coupon && item.dig("applied", "coupon", "action") != plan["coupon_action"]
          return "succeeded" if points || coupon
        end
        "unknown"
      end
    end
  end
end
