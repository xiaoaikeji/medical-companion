module Appointments
  # The parent serializes changes to the engagement. Cash and settlement
  # reservations live only on the payment that funded this segment.
  class OvertimeRefund
    BASIS = ServiceRefund::BASIS.except("partial").merge("unused" => "未使用，退清本段", "agreed" => "按本段协商核退余额").freeze

    def self.preview(session, id, segment:, requested_cents: nil)
      locked(session, id, segment) do |flow|
        cash = flow.quote(requested_cents)
        cash.merge("ticket" => verifier.generate(cash, purpose: flow.scope))
      end
    end

    def self.request!(session, id, segment:, ticket:, reason:)
      locked(session, id, segment) do |flow|
        cash = verifier.verified(ticket, purpose: flow.scope) if ticket.is_a?(String)
        raise Catalog::Error, "请重新核对本段试算" unless cash.is_a?(Hash)
        flow.submit!(cash, Change.note(reason))
      end
    end

    def self.history(session, id, segment:)
      locked(session, id, segment, &:history)
    end

    def self.locked(session, id, segment)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |buyer, identity|
        scope = Order.appointments.where(id: Directory.id(id), user_id: buyer.id)
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) do |parent|
          row = OvertimeLedger.new(parent).rows.find { |r| r.id == Directory.id(segment) }
          raise Patients::Denied unless row && row.user_id == buyer.id && row.app_id == parent.app_id
          yield new(parent, row, identity)
        end
      end
    end

    def self.verifier = Rails.application.message_verifier("overtime-refund-request")
    private_class_method :locked, :new, :verifier

    def self.purpose(row, number) = [ "overtime", row.parent_order_id, row.id, row.user_id, row.payment_no, number ].to_json

    def self.reason_for(row, item)
      return unless item["kind"] == "overtime" && item["applicant_id"] == row.user_id && item["payment_no"] == row.payment_no
      RefundReview.note_cipher.decrypt_and_verify(item.fetch("reason"), purpose: purpose(row, item.fetch("refund_no")))
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, KeyError, TypeError
      nil
    end

    def self.review_basis!(parent, row, item, reservation: nil)
      identity = UserApp.lock("FOR SHARE").find_by(id: item["identity_id"], user_id: row.user_id, status: "active")
      original = item.dig("suggestion", "basis", "cash")
      unless identity && App.wechat_mini_programs.lock("FOR SHARE").find_by(appid: identity.appid)&.accessible? &&
          original.is_a?(Hash) && %w[amount_cents requested_cents suggested_cents version].all? { |key| original[key] == item[key] } &&
          reason_for(row, item).present? && row.refund_status == "processing" &&
          item["transaction_no"] == row.payment["transaction_no"]
        raise Catalog::Error, "请核实申请人和本段原交易"
      end
      new(parent, row, identity).quote(item["requested_cents"], current: item, reservation: reservation)
    end

    def initialize(parent, row, identity)
      @parent, @row, @identity = parent, row, identity
      @finding = row.details["extra_review"] || {}
      @balance = RefundBalance.new(row)
    end

    def scope = [ @parent.id, @row.id, @row.user_id, @row.payment_no ].to_json
    def history = @row.overtime_refunds.reverse.map { |item| result(item) }

    def quote(cents, current: nil, reservation: nil)
      unless cents.nil? || (cents.is_a?(Integer) && cents.positive? && cents < 2**63)
        raise Catalog::Error, "申请金额请按正整数分填写，或留空"
      end
      usage = verify_usage!
      issue = @balance.reconcile(current, allow_pending: true)
      raise Catalog::Error, "本段已退清或已全部占用" if issue == "refunded"
      raise Catalog::Error, CancellationRefund::REASONS.fetch(issue) if issue
      @balance.verify_receipt!
      origin = App.wechat_mini_programs.lock("FOR SHARE").find_by(id: @parent.app_id)
      unless origin&.accessible? && @parent.source["appid"] == origin.appid &&
          UserApp.for_app(origin).lock("FOR SHARE").find_by(user_id: @row.user_id, status: "active")
        raise Catalog::Error, "请核实原单来源和下单账号"
      end
      available = @balance.available
      unless @row.refund_items.all? { |r| valid_record?(r) } && (!current || (reservation || current["amount_cents"]) <= available)
        raise Catalog::Error, "请核实本段原申请和付款归属"
      end
      reserved = [ cents || available, available ].min
      reference = @finding["refund_target"].to_i - @row.refunded - @balance.reserved
      if usage == "unused"
        basis = "unused"
        suggested = reserved = available
      elsif cents
        basis = cents > available ? "limit" : "request"
        suggested = reserved
      elsif reference.positive?
        basis = "agreed"
        suggested = [ reference, available ].min
      else
        basis = "manual"
      end
      { "version" => @row.lock_version, "usage" => usage, "paid_cents" => @row.paid, "refunded_cents" => @row.refunded,
        "reserved_cents" => @balance.reserved, "ceiling_cents" => available, "requested_cents" => cents,
        "amount_cents" => reserved, "suggested_cents" => suggested, "basis" => basis,
        "reference_cents" => (reference if reference.positive?),
        "proof" => Checkout.fingerprint([ @parent.status, @parent.fulfillment["ended_at"], @parent.assignment["handover"],
          @parent.fulfillment["termination"], @row.checkout, @row.fulfillment, @finding, @row.payment ].to_json) }.compact
    end

    def self.follow_up!(admin, id, segment:, version:, refund_no:, action:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        orders = scope.appointments.where(id: Directory.id(id))
        raise Patients::Denied unless orders.exists?
        PaymentReceiver.locked(orders) do |parent|
          row = OvertimeLedger.new(parent).rows.find { |r| r.id == Directory.id(segment) }
          raise Patients::Denied unless row && scope.supplements.exists?(row.id)
          raise Catalog::Error, "本段已变化，请刷新核实" unless row.lock_version == version
          Completion.verify_round!(parent)
          OvertimeRules.verify_segment!(parent, row)
          balance = RefundBalance.new(row)
          balance.verify_receipt!
          item = OvertimeRefundReceipt.new(row, refund_no).item
          raise Catalog::Error, "请核实本段原付款与退款" if item["issue"] || !balance.unique_number?(item)
          case action
          when "extra_reapply"
            reapply!(parent, row, item, actor)
          when "extra_restore"
            unless item["status"] == "succeeded" && item["verified_at"] && item["follow_up"].present?
              raise Catalog::Error, "请先核实退款成功凭据和本段差异"
            end
            OvertimeRefundRestoration.new(parent, row, item).apply!
            row.save!
            Overtime.record!(parent, "extra_restored", actor: actor, row: row, refund: item)
            item["follow_up"].blank?
          else
            raise Catalog::Error, "请核对本段办理方式"
          end
        end
      end
    rescue Payments::InvalidResult
      raise Catalog::Error, "请核实本段原退款记录"
    end

    def self.reapply!(parent, row, item, actor)
      unless item["status"] == "failed" && item["channel_state"] == "CLOSED" && item["verified_at"] &&
          item["attempted"] && item["failure_reason"] && item["channel_refund_no"].present? && !item["refunded_at"] &&
          item["payer_refund_cents"].to_i.zero? && row.overtime_refunds.none? { |r| r["previous_refund_no"] == item["refund_no"] } &&
          row.refund_items.none? { |r| r["issue"] || r["status"].in?(%w[processing pending unknown]) }
        raise Catalog::Error, "先核实原申请终止且未退款，不能重复提单"
      end
      identity = UserApp.lock("FOR SHARE").find_by(id: item["identity_id"], user_id: row.user_id, status: "active")
      raise Patients::Denied unless identity && App.wechat_mini_programs.lock("FOR SHARE").find_by(appid: identity.appid)&.accessible?
      flow = new(parent, row, identity)
      cash = flow.quote(item.fetch("amount_cents"))
      reason = reason_for(row, item)
      raise Catalog::Error, "原申请或额度已变化" unless reason.present? && cash["amount_cents"] == item["amount_cents"]
      flow.submit!(cash, reason, previous: item, actor: actor)
    end
    private_class_method :reapply!

    def submit!(cash, reason, previous: nil, actor: nil)
      existing = @row.overtime_refunds.find { |item| item["version"] == cash["version"] }
      if existing
        raise Catalog::Error, "请核对原申请" unless self.class.reason_for(@row, existing) == reason &&
          existing["requested_cents"] == cash["requested_cents"]
        return result(existing)
      end
      raise Catalog::Error, "本段情况已变化，请重新试算" unless cash == quote(cash["requested_cents"])
      number = @balance.number!
      now = Time.current.iso8601(6)
      original = cash.merge("reason" => cash.fetch("basis"))
      item = cash.slice("version", "requested_cents", "amount_cents", "suggested_cents").merge(
        "kind" => "overtime", "decision" => "manual", "status" => "requested", "requested_at" => now,
        "applicant_id" => @row.user_id, "identity_id" => @identity.id, "payment_no" => @row.payment_no,
        "transaction_no" => @row.payment.fetch("transaction_no"), "refund_no" => number,
        "reason" => RefundReview.note_cipher.encrypt_and_sign(reason, purpose: self.class.purpose(@row, number)),
        "suggestion" => { "calculated_at" => now, "basis" => { "cash" => original } })
      item.merge!("previous_refund_no" => previous["refund_no"], "reapplied_by" => actor.id) if previous
      if @row.details.dig("commission", "status") == "pending"
        @row.details["commission"]["status"] = "paused"
        @row.details["paused_for_extra_refund"] = true
      end
      @row.update!(refund: @row.refund.merge("items" => @row.refund_items + [ item ]), refund_status: "processing")
      Overtime.record!(@parent, previous ? "extra_reapplied" : "extra_refund", actor: actor || @parent.user, row: @row, refund: item)
      result(item)
    end

    private

    def result(item)
      raise Patients::Denied unless valid_record?(item)
      item.slice("refund_no", "requested_at", "status", "requested_cents", "previous_refund_no", "refunded_at").merge(
        "payer_refund_cents" => (item["payer_refund_cents"] if item["status"] == "succeeded"),
        "approved_cents" => item.dig("approval", "actions", "amount_cents")).compact
    end

    def valid_record?(item)
      item["kind"] == "overtime" && item["payment_no"] == @row.payment_no &&
        item["transaction_no"] == @row.payment["transaction_no"] && item["applicant_id"] == @row.user_id
    end

    def verify_usage!
      Completion.verify_round!(@parent)
      plan = OvertimeRules.verify_segment!(@parent, @row)
      unless @parent.taker&.user_id == @parent.assignment["taker_user_id"] && @parent.user.status == "active" &&
          @parent.fulfillment["started_at"] && @parent.status.in?(%w[in_service pending_completion completed cancelled]) &&
          plan["units"].is_a?(Integer) && plan["units"].positive? &&
          plan["unit_cents"] == @parent.snapshot.dig("overtime", "unit_cents") &&
          plan["unit_minutes"] == @parent.snapshot.dig("overtime", "unit_minutes") &&
          plan["units"] * plan.fetch("unit_cents") == @row.paid && plan["units"] * plan.fetch("unit_minutes") == plan["minutes"] &&
          @row.paid.positive? && @row.paid_at && @row.paid_at <= Time.current && @row.item["price"] == @row.paid &&
          @row.scheduled_at + plan.fetch("minutes").minutes == Time.iso8601(plan.fetch("end_at")) &&
          !@row.details["extra_hold"] && !@row.details["extension_state"]
        raise Catalog::Error, "请先核实承接人、本段时段及付款"
      end
      if @finding.present?
        unless @finding["number"] == @row.order_no && @finding["payment_no"] == @row.payment_no &&
            @finding["at"] && @finding["admin_id"] && @finding["note"].present?
          raise Catalog::Error, "请先核对本段核实记录"
        end
      end
      if @row.status == "cancelled"
        unless @finding["decision"] == "unused" && @finding["refund_due"] == @row.paid &&
            !@row.fulfillment["started_at"] && !@row.fulfillment["ended_at"] && !@row.details["commission"]
          raise Catalog::Error, "请先核对未使用及取消依据"
        end
        return "unused"
      end
      settled = @parent.completed_at && @parent.fulfillment["state"] == "completed" && @parent.fulfillment["completion_method"]
      submitted = @parent.fulfillment["completion_submitted_at"] && !@parent.completed_at
      unless @row.status.in?(%w[pending_completion completed]) && @parent.status == @row.status &&
          (@row.status == "completed" ? settled : submitted) &&
          (!@parent.fulfillment["termination"] || @parent.fulfillment.dig("termination", "result") == "partial")
        raise Catalog::Error, "请先核实原服务结束和本段实际履行"
      end
      started, ended = %w[started_at ended_at].map { |key| Time.iso8601(@row.fulfillment.fetch(key)) }
      partial = ended - started < plan["minutes"].minutes
      unless @row.paid_at <= started && started >= @row.scheduled_at && started < Time.iso8601(plan["end_at"]) &&
          started < ended && ended <= Time.iso8601(@parent.fulfillment.fetch("ended_at")) && ended <= Time.current &&
          partial == @row.details["partial"] && @row.completed_at == @parent.completed_at
        raise Catalog::Error, "请核实本段实际起止与原单记录"
      end
      return "full" if !partial && @finding.empty?
      unless partial && @finding["decision"] == "partial" && @finding.dig("finding", "evidence").present? &&
          @finding.dig("finding", "reviewer_id") && @finding.dig("finding", "closed_at") &&
          @finding["refund_target"] == @finding["refund_due"] && @finding["refund_target"].is_a?(Integer) &&
          @finding["refund_target"].between?(0, @row.paid) && @finding["commission_cents"].is_a?(Integer) && @finding["commission_cents"] >= 0
        raise Catalog::Error, "请先核实部分履行并分别核定退款和佣金"
      end
      "partial"
    rescue KeyError, ArgumentError, TypeError
      raise Catalog::Error, "请先核实本段交易与起止依据"
    end
  end
end
