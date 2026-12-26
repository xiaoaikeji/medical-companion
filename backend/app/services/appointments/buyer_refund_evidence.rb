module Appointments
  # Read the original audit and the exact reservation after the business
  # transaction commits. No refund operation, channel lookup or notification.
  class BuyerRefundEvidence
    Evidence = Data.define(:order_id, :user_id, :app_id, :refund_no, :kind, :stage, :occurred_at, :amount_cents, :payer_refund_cents) do
      def event = EVENTS.fetch(stage)
      def node = Digest::SHA256.hexdigest([ order_id, user_id, "appointment.refund", refund_no, stage ].to_json)
    end

    # A candidate action alone is never proof, especially extra_refund_checked.
    ACTIONS = {
      "appointment.service_refund" => "requested", "appointment.cancel_confirmed" => "requested",
      "appointment.refund_reserved" => "requested", "appointment.refund_reapplied" => "requested",
      "appointment.extra_refund" => "requested", "appointment.extra_reapplied" => "requested",
      "appointment.refund_succeeded" => "succeeded", "appointment.extra_refund_succeeded" => "succeeded",
      "appointment.extra_refund_checked" => "succeeded",
      "appointment.refund_failed" => "failed", "appointment.extra_refund_failed" => "failed"
    }.freeze

    EVENTS = ACTIONS.values.uniq.index_with { |stage| "appointment.refund_#{stage}" }.freeze

    def self.resolve(order_id:, log_id:)
      return if Order.current_transaction.open? || !order_id.is_a?(Integer) || !log_id.is_a?(Integer)
      Order.uncached do
        recheck(Order.appointments.find_by(id: order_id), Log.find_by(id: log_id))
      end
    end

    # Publication holds the original order lock before reading the supplement.
    # Delivery and desk projections recheck fresh records without taking locks.
    def self.recheck(order, log, lock_segment: false)
      return unless order && !order.supplement? && log&.persisted? && ACTIONS.key?(log.action) &&
        log.category == "appointment" && log.status == "success" && log.target_type == "Order" && log.target_id == order.id &&
        log.created_at <= Time.current && log.details.is_a?(Hash) && log.details["order_no"] == order.order_no
      number = log.details["refund_no"]
      return unless number.is_a?(String) && Payments::NUMBER.match?(number)
      return unless order.app&.provider == "wechat" && order.source.is_a?(Hash) &&
        order.source.values_at("platform", "appid") == [ "wechat", order.app.appid ]
      new(order, log, number).resolve(lock_segment)
    rescue ArgumentError, KeyError, TypeError, Payments::InvalidResult
      nil
    end
    private_class_method :new

    def initialize(order, log, number)
      @order, @log, @number = order, log, number
      @details, @stage = log.details, ACTIONS.fetch(log.action)
      @extra = log.action.start_with?("appointment.extra_")
    end

    def resolve(lock_segment)
      @row = @extra ? segment(lock_segment) : @order
      return unless @row && @row.refund.is_a?(Hash) && @row.refund_items.is_a?(Array) && @row.refund_items.all?(Hash)
      matches = @row.refund_items.select { |item| item["refund_no"] == @number }
      return unless matches.one?
      @item = matches.first
      @kind, @amount = @item.values_at("kind", "amount_cents")
      return unless @item["status"] == @stage && !@item["issue"] && !@details["issue"] && payment? && kind?
      requested = Time.iso8601(@item.fetch("requested_at"))
      return unless @row.paid_at <= requested && requested <= @log.created_at
      if @stage == "requested"
        return unless registered?
        at = requested
      else
        at = Time.iso8601(@item.fetch("verified_at"))
        return unless at <= @log.created_at && result?(requested, at)
      end
      Evidence.new(@order.id, @order.user_id, @order.app_id, @number, @kind, @stage, at, @amount, @item["payer_refund_cents"])
    end

    private

    def segment(lock_segment)
      number = @details["number"]
      return unless number.is_a?(String) && number.present?
      rows = Order.for_parents(@order.id)
      rows = rows.lock if lock_segment
      row = rows.find_by(order_no: number, user_id: @order.user_id, app_id: @order.app_id,
        patient_id: @order.patient_id, service_id: @order.service_id)
      row if row && row.checkout.is_a?(Hash) && row.checkout["choice"] == "overtime" && row.checkout["parent_id"] == @order.id
    end

    def payment?
      payment = @row.payment
      @row.payment_status == "paid" && payment.is_a?(Hash) && !payment["issue"] &&
        @row.paid == @row.payable && @amount.is_a?(Integer) && @amount.between?(1, @row.paid) &&
        Payments::NUMBER.match?(@row.payment_no) && Payments::PROVIDER_NUMBER.match?(payment["transaction_no"]) &&
        payment.values_at("channel", "trade_state", "paid_cents") == [ "wechat", "SUCCESS", @row.paid ] &&
        Time.iso8601(payment.fetch("paid_at")) == @row.paid_at &&
        @item.values_at("payment_no", "transaction_no") == [ @row.payment_no, payment["transaction_no"] ] &&
        @row.details.dig("refund", "items").blank? && RefundBalance.new(@row).unique_number?(@item)
    end

    def kind?
      return false unless @extra == (@kind == "overtime")
      case @kind
      when "cancellation"
        @order.status == "cancelled" && @order.cancellation["closed_at"] && @order.cancellation["reason"] == @item["reason"] &&
          (!@order.fulfillment["started_at"] || @order.fulfillment.dig("termination", "result") == "not_started")
      when "service"
        @item["applicant_id"] == @order.user_id && @order.status.in?(%w[pending_completion completed]) &&
          @order.cancellation.blank? && @order.fulfillment.values_at("started_at", "ended_at").all?(&:present?)
      when "overtime"
        @item["applicant_id"] == @order.user_id && @details["step"] == @stage && @details["amount_cents"] == @amount
      end
    end

    def actor?(source, type = nil, id = nil)
      [ @log.source, @log.actor_type, @log.actor_id ] == [ source, type, id ]
    end

    def registered?
      return false unless @row.refund_status == "processing" && @item.values_at("review", "reviewed_at", "approval",
        "attempted", "attempted_at", "submitted_at", "channel_state", "channel_refund_no", "verified_at",
        "payer_refund_cents", "refunded_at", "failure_reason").all?(&:nil?)
      cancellation = @kind == "cancellation"
      if cancellation
        return false unless @details.values_at("result", "route", "reason") == [ "cancelled", "applied", @item["reason"] ]
      else
        return false unless @details.values_at("amount_cents", "requested_cents", "suggested_cents") ==
          @item.values_at("amount_cents", "requested_cents", "suggested_cents") && (@extra || @details["kind"] == "service")
      end

      if @item["previous_refund_no"]
        action = @extra ? "appointment.extra_reapplied" : "appointment.refund_reapplied"
        admin = @item[cancellation ? "applicant_id" : "reapplied_by"]
        @log.action == action && admin.present? && actor?("admin", "Admin", admin) && previous_failed?
      elsif cancellation
        @log.action.in?(%w[appointment.cancel_confirmed appointment.refund_reserved]) && actor?("system")
      else
        @log.action == (@extra ? "appointment.extra_refund" : "appointment.service_refund") && actor?("user", "User", @order.user_id)
      end
    end

    def previous_failed?
      prior = @row.refund_items.select { |entry| entry["refund_no"] == @item["previous_refund_no"] }
      keys = %w[kind payment_no transaction_no]
      prior.one? && prior.first.slice(*keys) == @item.slice(*keys) && closed?(prior.first)
    end

    def closed?(item)
      item["status"] == "failed" && item["channel_state"] == "CLOSED" && item["failure_reason"].present? &&
        item["attempted"] == true && item["channel_refund_no"].present? && item["verified_at"].present? &&
        !item["issue"] && !item["refunded_at"] && item["payer_refund_cents"].in?([ nil, 0 ])
    end

    def result?(requested, verified)
      return false unless actor?("system") && @details["step"] == @stage && @item["attempted"] == true &&
        Payments::PROVIDER_NUMBER.match?(@item["channel_refund_no"]) && approved?
      times = @item.fetch_values("reviewed_at", "attempted_at", "submitted_at").map { |stamp| Time.iso8601(stamp) }
      return false unless [ requested, *times, verified ].each_cons(2).all? { |a, b| a <= b }
      paid_back = @row.refund_items.select { |entry| entry["status"] == "succeeded" }
      return false unless @row.refunded == paid_back.sum { |entry| entry.fetch("amount_cents") } && @row.refunded <= @row.paid
      return closed?(@item) && !@details["cash"] if @stage == "failed"

      cash = @item["payer_refund_cents"]
      return false unless @item["channel_state"] == "SUCCESS" && !@item["failure_reason"] &&
        cash.is_a?(Integer) && cash.between?(0, @amount) && restored_or_pending?
      return true unless @extra

      @details["cash"] == cash && (@log.action == "appointment.extra_refund_succeeded" || prior_success?(verified))
    end

    def approved?
      approval = @item.fetch("approval")
      return false unless approval.is_a?(Hash) && approval["method"] == @item["decision"] &&
        approval["approved_at"] == @item["reviewed_at"] && approval.dig("actions", "amount_cents") == @amount
      return false unless (@kind == "cancellation" && approval["method"] == "auto_service") ||
        (approval["method"] == "manual" && @item["reviewer_id"].present?)
      unless @extra
        return false unless @details.values_at("kind", "cents") == [ @kind, @amount ]
        return RefundReceipt.receiver(@row, @number).new(@row, @number).item == @item
      end

      # The receipt handler locks the parent. A read-only check must use
      # the stored review without entering the payment lock sequence.
      basis = @item.fetch("review")
      basis.is_a?(Hash) && basis.values_at("parent_id", "refund_no", "order_no", "payment_no", "user_id", "app_id") ==
        [ @order.id, @number, @row.order_no, @row.payment_no, @order.user_id, @order.app_id ] &&
        basis.dig("cash", "paid_cents") == @row.paid && basis.dig("cash", "usage").in?(%w[unused partial full])
    end

    def restored_or_pending?
      applied, pending = @item.values_at("applied", "follow_up")
      return @item.dig("applied", "commission").present? || @item.dig("follow_up", "commission").present? if @extra
      return false unless applied.is_a?(Hash) && pending.is_a?(Hash)
      @kind == "cancellation" || %w[checkout commission].all? { |key| applied[key].present? || pending[key].present? }
    end

    # A missing cash amount can be supplied on a later check. A check alone
    # never proves that this segment and this refund actually succeeded.
    def prior_success?(verified)
      Log.where(target_type: "Order", target_id: @order.id, category: "appointment", source: "system",
        actor_type: nil, actor_id: nil, status: "success", action: "appointment.extra_refund_succeeded", created_at: verified..@log.created_at)
        .where("id < ?", @log.id)
        .where("details @> ?::jsonb", @details.slice("order_no", "number", "refund_no", "step", "amount_cents")
          .merge("issue" => "cash", "cash" => nil).to_json).exists?
    end
  end
end
