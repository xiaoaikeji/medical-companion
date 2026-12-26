module Appointments
  # Intake on the base service payment. A signed preview binds the buyer,
  # original transaction and version. Opening a preview reserves nothing.
  class ServiceRefund
    ACTIONS = { "appointment.service_refund" => "申请服务售后退款", "appointment.service_approved" => "核准服务售后退款",
      "appointment.service_rejected" => "驳回服务售后退款" }.freeze
    BASIS = { "request" => "按申请试算", "limit" => "按可退上限试算", "partial" => "按中断核退试算",
      "manual" => "待客服定额" }.freeze

    def self.preview(session, id, requested_cents: nil)
      locked(session, id) do |flow|
        quote = flow.quote(requested_cents)
        quote.merge("ticket" => verifier.generate(quote, purpose: flow.scope))
      end
    end

    def self.request!(session, id, ticket:, reason:)
      locked(session, id) do |flow|
        quote = verifier.verified(ticket, purpose: flow.scope) if ticket.is_a?(String)
        raise Catalog::Error, "请重新核对本单退款金额" unless quote.is_a?(Hash)
        flow.submit!(quote, Change.note(reason))
      end
    end

    def self.history(session, id)
      locked(session, id) { |flow| flow.history }
    end

    def self.locked(session, id)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      scope = Order.appointments.where(id: Directory.id(id))
      keys = nil
      resolve_bindings = lambda do |user_id|
        keys = binding_keys(scope.where(user_id: user_id).select(:user_id, :app_id, :payment).take)
        keys.fetch(:bindings).map(&:first)
      end
      session.transaction(resolve_binding_ids: resolve_bindings) do |buyer, identity|
        with_order(scope.where(user_id: buyer.id), keys) { |order| yield new(order, identity) }
      end
    end

    def self.verifier = Rails.application.message_verifier("appointment-service-refund")
    private_class_method :locked, :new, :verifier

    def self.reason_for(order, item)
      return unless item["kind"] == "service" && item["applicant_id"] == order.user_id && item["payment_no"] == order.payment_no
      RefundReview.note_cipher.decrypt_and_verify(item.fetch("reason"), purpose: purpose(order, item["refund_no"]))
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, KeyError, TypeError
      nil
    end

    def self.purpose(order, number) = [ "service-refund", order.id, order.user_id, number ].to_json

    def initialize(order, identity)
      @order, @identity = order, identity
      @balance = RefundBalance.new(order)
      @data = order.fulfillment
    end

    def scope = [ @order.id, @order.user_id, @order.payment_no ].to_json

    def history
      @order.service_refunds.reverse.map do |item|
        raise Patients::Denied unless item["applicant_id"] == @order.user_id && item["payment_no"] == @order.payment_no
        result(item)
      end
    end

    # The current session, applicant, booking origin and payer may all
    # differ. Both sides lock the relevant bindings by id before the buyer.
    def self.binding_keys(order, number = nil)
      raise Patients::Denied unless order
      request = order.service_refunds.find { |item| item["refund_no"] == number } if number
      payer = order.payment["identity_id"]
      applicant = request&.dig("identity_id")
      bindings = UserApp.where(user_id: order.user_id)
      origin = bindings.where(provider: "wechat", appid: App.where(id: order.app_id).select(:appid))
      linked = origin.or(bindings.where(id: [ payer, applicant ].compact)).order(:id)
      { user: order.user_id, origin: order.app_id, payer: payer, applicant: applicant,
        bindings: linked.pluck(:id, :provider, :appid) }
    end

    # Never acquire a replacement binding out of order after waiting. Only
    # the fresh locked row can authorize the action or establish a balance.
    def self.with_order(scope, keys, number = nil)
      PaymentReceiver.locked(scope.where(user_id: keys.fetch(:user))) do |order|
        unless binding_keys(order, number) == keys
          raise Catalog::Error, "原申请或付款账号已变化，请重新核实"
        end
        yield order
      end
    end
    private_class_method :binding_keys, :with_order

    def self.with_review_locks(scope, number, execution: false, &block)
      Order.uncached do
        Order.transaction do
          hint = scope.select(:user_id, :app_id, :payment, :refund).take
          # After submission, a receipt depends on the original transaction,
          # not on live bindings. Never use this path to initiate a refund.
          raise Payments::DeliveryError, "找不到原支付单" if execution && !hint
          if execution && hint.service_refunds.any? { |r| r["refund_no"] == number && r["attempted"] }
            next PaymentReceiver.locked(scope) do |order|
              raise Payments::InvalidResult unless ServiceRefundReceipt.new(order, number).item["attempted"]
              block.call(order)
            end
          end

          keys = binding_keys(hint, number)
          ids = keys.fetch(:bindings).map(&:first)
          locked = UserApp.where(user_id: keys.fetch(:user), id: ids).order(:id).lock("FOR SHARE").pluck(:id)
          raise Catalog::Error, "申请或付款账号已变化，请重新核实" unless locked == ids
          with_order(scope, keys, number, &block)
        end
      end
    end

    def self.follow_up!(admin, id, version:, refund_no:, action:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        row = scope.appointments.where(id: Directory.id(id))
        with_review_locks(row, refund_no) do |order|
          raise Catalog::Error, "请核对原退款单号" unless refund_no.is_a?(String) && Payments::NUMBER.match?(refund_no)
          request = ServiceRefundReceipt.new(order, refund_no).item
          balance = RefundBalance.new(order)
          unless version == order.lock_version && !request["issue"] && balance.unique_number?(request) &&
              order.status.in?(%w[pending_completion completed]) && !order.payment_review? && order.cancellation.blank?
            raise Catalog::Error, "原单办理进度已变化，请刷新核实"
          end
          Completion.verify_round!(order)
          balance.verify_receipt!
          Settlement.new(order).verify_settled!
          case action
          when "service_reapply"
            reapply!(order, request, actor)
          when "service_benefits"
            raise Catalog::Error, "请核实未完成项" unless request["follow_up"].present? && request["status"] == "succeeded"
            ServiceRefundRestoration.new(order, request).apply!
            order.save!
            Completion.recheck!(order.id, review_only: true)
            Log.record!(source: "admin", actor: actor, target: order, category: "appointment", action: "appointment.refund_benefits",
              details: { kind: "service", order_no: order.order_no, refund_no: refund_no, benefits: request["follow_up"].keys })
            request["follow_up"].empty?
          else
            raise Catalog::Error, "请核对服务售后办理方式"
          end
        end
      end
    end

    # Only the authorized original-order follow-up may derive a new
    # application, explicitly attributed to staff and linked to its predecessor.
    def self.reapply!(order, prior, actor)
      unless order.service_refunds.include?(prior) && !prior["issue"] &&
          prior["status"] == "failed" && prior["channel_state"] == "CLOSED" && prior["verified_at"] &&
          prior["failure_reason"] && prior["attempted"] && prior["channel_refund_no"].present? &&
          !prior["refunded_at"] && prior["payer_refund_cents"].to_i.zero? && prior["applicant_id"] == order.user_id &&
          order.service_refunds.none? { |item| item["previous_refund_no"] == prior["refund_no"] } &&
          order.refund_items.none? { |row| row["status"].in?(%w[processing unknown pending]) }
        raise Catalog::Error, "请先核实原渠道终止且未退款，不能重复发起"
      end
      identity = UserApp.lock("FOR SHARE").find_by!(id: prior["identity_id"], user_id: order.user_id, status: "active")
      flow = new(order, identity)
      reason = reason_for(order, prior)
      cash = flow.quote(prior.fetch("amount_cents"))
      raise Catalog::Error, "原申请依据或余额已变化" if reason.blank? || cash["amount_cents"] != prior["amount_cents"]
      flow.submit!(cash, reason, previous: prior, actor: actor)
    end

    private_class_method :reapply!

    # Re-evaluate today's limit without charging the application against itself.
    def self.review_basis!(order, item)
      identity = UserApp.lock("FOR SHARE").find_by(id: item["identity_id"], user_id: order.user_id)
      unless identity && order.refund_status == "processing" && item["applicant_id"] == order.user_id &&
          item["transaction_no"] == order.payment["transaction_no"] && reason_for(order, item).present?
        raise Catalog::Error, "请核实原申请、下单账号及付款凭据"
      end
      new(order, identity).quote(item["requested_cents"], current: item)
    end

    def quote(cents, current: nil)
      unless cents.nil? || (cents.is_a?(Integer) && cents.positive? && cents < 2**63)
        raise Catalog::Error, "申请金额请按正整数分填写，或留空"
      end
      verify_service!
      issue = @balance.reconcile(current, allow_pending: true)
      raise Catalog::Error, "本笔实付已退清或已全部占用" if issue == "refunded"
      raise Catalog::Error, CancellationRefund::REASONS.fetch(issue) if issue
      @balance.verify_receipt!
      Settlement.new(@order).verify_settled!
      if current && current["amount_cents"] > @balance.available
        raise Catalog::Error, "原申请占用与剩余额度不符，请先核账"
      end
      available = @balance.available
      reserved = [ cents || available, available ].min
      reference = interruption_amount
      if cents
        basis = cents > available ? "limit" : "request"
        suggested = reserved
      elsif reference
        basis = "partial"
        suggested = reference
      else
        basis = "manual"
      end
      { "version" => @order.lock_version, "requested_cents" => cents, "amount_cents" => reserved,
        "paid_cents" => @order.paid, "refunded_cents" => @order.refunded, "reserved_cents" => @balance.reserved,
        "ceiling_cents" => available, "suggested_cents" => suggested, "basis" => basis,
        "reference_cents" => (reference if current) }.compact
    end

    def submit!(preview, reason, previous: nil, actor: nil)
      # Replays return the accepted application even after later reservations
      # exhaust the balance. A changed request must obtain a fresh preview.
      existing = @order.service_refunds.find { |item| item["version"] == preview["version"] }
      if existing
        unless existing["requested_cents"] == preview["requested_cents"] && self.class.reason_for(@order, existing) == reason
          raise Catalog::Error, "本次申请已提交，请核对原单进度"
        end
        return result(existing)
      end
      raise Catalog::Error, "原单已变化，请重新试算" unless preview == quote(preview["requested_cents"])

      number = @balance.number!
      now = Time.current.iso8601(6)
      cash = preview.slice("paid_cents", "refunded_cents", "reserved_cents", "ceiling_cents")
      cash["reason"] = preview.fetch("basis")
      evidence = @data["termination"]&.slice("closed_at", "reviewer_id", "refund_due", "refund_target")
      encrypted = RefundReview.note_cipher.encrypt_and_sign(reason, purpose: self.class.purpose(@order, number))
      item = preview.slice("version", "requested_cents", "amount_cents", "suggested_cents").merge(
        "kind" => "service", "status" => "requested", "decision" => "manual", "requested_at" => now,
        "applicant_id" => @order.user_id, "identity_id" => @identity.id, "reason" => encrypted,
        "payment_no" => @order.payment_no, "transaction_no" => @order.payment.fetch("transaction_no"), "refund_no" => number,
        "suggestion" => { "calculated_at" => now, "basis" => { "cash" => cash, "termination" => evidence }.compact })
      item.merge!("previous_refund_no" => previous["refund_no"], "reapplied_by" => actor.id) if previous
      @order.update!(refund: @order.refund.merge("items" => @order.refund_items + [ item ]), refund_status: "processing")
      Completion.recheck!(@order.id)
      log = Log.record!(source: actor ? "admin" : "user", category: "appointment", actor: actor || @order.user, target: @order,
        action: actor ? "appointment.refund_reapplied" : "appointment.service_refund", details: item.slice("refund_no", "requested_cents", "amount_cents",
          "suggested_cents").merge("order_no" => @order.order_no, "kind" => "service", "basis" => preview["basis"]))
      AppointmentRefundNoticeWorker.enqueue_after_commit(log)
      result(item)
    end

    private

    def result(item)
      item.slice("refund_no", "requested_at", "status", "requested_cents")
    end

    def verify_service!
      raise Catalog::Error, "服务进行中，请先按实际情况办理中断或完成" if @order.status == "in_service"
      raise Catalog::Error, "请先核实服务中断结果" if @data["state"] == "interrupted"
      raise Catalog::Error, "仅办理有原实付的服务售后" unless @order.status.in?(%w[pending_completion completed]) &&
        @order.payment_status == "paid" && @order.paid.positive? && @order.checkout&.dig("choice").in?(%w[none member coupon]) &&
        @order.cancellation.blank? && !@order.cancellation_request && @order.scheduled_at && @order.taker_id
      Completion.verify_round!(@order)
      raise Patients::Denied unless @order.taker.user_id == @order.assignment["taker_user_id"]
      started = Time.iso8601(@data.fetch("started_at"))
      ended = Time.iso8601(@data.fetch("ended_at"))
      start_event = Array(@order.details["fulfillment_events"]).any? do |event|
        event["action"].in?(%w[started assisted]) && event["attempt_no"] == @data["attempt_no"]
      end
      unless start_event && @order.paid_at <= started && Time.iso8601(@data.fetch("checked_in_at")) <= started &&
          started <= ended && ended <= Time.current && finished?(ended)
        raise Catalog::Error, "请核对原服务实际起止与完成记录"
      end
    rescue ArgumentError, TypeError, KeyError
      raise Catalog::Error, "请核实原服务履约依据"
    end

    def finished?(ended)
      if @order.status == "completed"
        return false unless @data["state"] == "completed" && @order.completed_at && @order.completed_at >= ended
        return @data.dig("termination", "result") == "partial" if @data["completion_method"] == "partial"
        return false unless @data["completion_method"].in?(%w[confirmed auto_completed])
      elsif @data["state"] != "submitted" || @order.completed_at
        return false
      end
      !@data["termination"] && @data["completion_submitted_at"] == @data["ended_at"]
    end

    # The interruption finding is a cumulative target, not another payment
    # or a second reservation. Count prior successes and pending amounts once.
    def interruption_amount
      finding = @data["termination"]
      return unless finding
      due, target = finding.values_at("refund_due", "refund_target")
      unless finding["closed_at"].present? && finding["reviewer_id"].present? && finding["evidence"].present? &&
          due.is_a?(Integer) && target.is_a?(Integer) && due.between?(0, target) && target <= @order.paid
        raise Catalog::Error, "请核实中断核退依据"
      end
      remaining = target - @order.refunded - @balance.reserved
      remaining if remaining.positive?
    end
  end
end
