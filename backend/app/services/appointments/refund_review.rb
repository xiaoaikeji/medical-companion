module Appointments
  # Only the original, unstarted service. No channel or ledger writes.
  class RefundReview
    Quote = Data.define(:basis, :suggestion, :actions, :ticket)
    COUPONS = { "return" => "退回原券", "reissue" => "补发一张", "none" => "不返券" }.freeze
    REASON = "服务未开始，按原支付退清剩余实付"

    def self.preview(admin, id, changes: {})
      locked(admin, id) { |flow| flow.quote(changes) }
    end

    def self.approve!(admin, id, ticket:, changes: {}, note: nil)
      locked(admin, id) { |flow| flow.approve(ticket, changes, note) }
    end

    def self.locked(admin, id)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        original = scope.appointments.where(id: Directory.id(id))
        raise ActiveRecord::RecordNotFound unless original.exists?
        PaymentReceiver.locked(original) { |row| yield new(row, actor) }
      end
    end

    # The refund JSON may appear in development SQL traces. Only the
    # authorized order detail renders the note, never the finance projection.
    def self.note_for(order, item = order.cancellation_request)
      note_cipher.decrypt_and_verify(item.fetch("review_note"), purpose: [ order.id, item.fetch("refund_no") ].to_json) ||
        "核准理由待核实"
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, KeyError, TypeError
      "核准理由待核实"
    end

    def self.note_cipher
      key = Rails.application.key_generator.generate_key("appointment refund review v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end

    def self.automatic!(id)
      PaymentReceiver.locked(Order.appointments.where(id: id)) do |row|
        item = row.cancellation_request
        next unless item && item["status"] == "requested" && item["decision"] == "auto_service"
        next unless CancellationRefund.recheck!(id, item["refund_no"]) == :auto_service
        flow = new(row, nil)
        flow.approve(nil, {}, nil)
      end
    end

    def self.sweep
      failures = []
      pattern = [ { kind: "cancellation", status: "requested", decision: "auto_service" } ]
      Order.appointments.where(status: "cancelled").where("refund->'items' @> ?::jsonb", pattern.to_json).find_each do |order|
        automatic!(order.id)
      rescue StandardError => error
        Rails.logger.warn("Refund review deferred (order #{order.id}, #{error.class.name})")
        failures << order.id
      end
      failures
    end

    private_class_method :locked, :new

    def initialize(row, actor)
      @order, @actor, @item, @facts = row, actor, row.cancellation_request, row.cancellation
    end

    def self.verify_approval!(row)
      item = row.cancellation_request
      method = item.fetch("decision")
      raise Catalog::Error, "请核实完整核准方案" unless item.dig("approval", "actions").is_a?(Hash) &&
        item.dig("suggestion", "basis").is_a?(Hash) && item["suggested_cents"].is_a?(Integer)
      if method == "auto_service"
        unless !item["reviewer_id"] && CancellationRefund.recheck!(row.id, item["refund_no"]) == :auto_service
          raise Catalog::Error, "自动全退资格已变化，请人工核实"
        end
      else
        reviewer = Admin.find(item.fetch("reviewer_id"))
        Admins::UserAccess.with_order_handler(reviewer) do |scope, _|
          raise Patients::Denied unless scope.exists?(row.id)
        end
      end
      approved = item.fetch("approval")
      changes = approved.fetch("actions").slice("return_points", "coupon_action").transform_values(&:to_s)
      quote = new(row, nil).quote(changes, approved: true)
      basis = item.dig("suggestion", "basis")
      # A change of lock_version alone does not invalidate a committed decision.
      unless approved["method"] == method && approved["approved_at"] == item["reviewed_at"] &&
          item["responsibility"] == row.cancellation["party"] && item["review_note"].present? &&
          note_for(row) != "核准理由待核实" && item["suggested_cents"] == quote.actions["amount_cents"] &&
          basis.except("version", "route") == quote.basis.except("version", "route") &&
          item.dig("suggestion", "actions") == quote.suggestion["actions"] && approved["actions"] == quote.actions &&
          item.slice(*quote.actions.keys) == quote.actions && (method != "auto_service" || quote.actions == quote.suggestion["actions"])
        raise Catalog::Error, "核准方案或原单依据已变化，请核实"
      end
    rescue KeyError, ActiveRecord::RecordNotFound
      raise Catalog::Error, "请核实原核准方案和经办权限"
    end

    def self.verify_follow_up!(row)
      new(row, nil).verify_case!
    end

    def quote(changes, approved: false)
      verify_original!(approved)
      basis = CancellationRefund.new(@order).review_basis!(@item)
      basis.merge!("party" => @facts["party"], "payment_no" => @order.payment_no, "order_no" => @order.order_no,
        "refund_no" => @item["refund_no"], "app_id" => @order.app_id, "payment_app_id" => @order.payment["app_id"],
        "user_id" => @order.user_id, "version" => @order.lock_version, "compensation" => compensation)
      basis["cash"] = { "available_cents" => basis.fetch("ceiling_cents"), "reference_cents" => basis.fetch("ceiling_cents"), "reason" => REASON }
      basis["commission"] = { "original_cents" => 0, "reason" => "未履约" }
      basis["route"] = @item["decision"]
      defaults = { "amount_cents" => basis.fetch("ceiling_cents"), "commission_cents" => 0, "commission_action" => "none" }
      benefits = RefundBenefits.new(@order, basis, defaults)
      plan = benefits.plan(changes)
      suggestion = { "basis" => basis, "actions" => defaults, "reason" => REASON }
      summary = { "退款上限" => basis["ceiling_cents"], "核定责任" => basis["party"],
        "可用积分" => basis.dig("points", "available"), "预计积分" => plan["expected_points"],
        "返还积分" => plan["return_points"], "返券方式" => plan["coupon_action"] }
      proof = [ @actor&.id, @order.id, Checkout.fingerprint([ suggestion, plan ].to_json), summary ]
      Quote.new(basis, suggestion, plan, verifier.generate(proof))
    end

    def approve(ticket, changes, note)
      result = quote(changes)
      if @actor
        proof = verifier.verified(ticket) if ticket.is_a?(String)
        current = verifier.verified(result.ticket)
        unless proof && proof == current
          changed = if proof && proof.first(2) == current.first(2) && proof.last.is_a?(Hash)
            current.last.keys.select { |key| current.last[key] != proof.last[key] }
          end
          fields = changed.present? ? changed.join("、") : "原单、权益或拟退方案"
          raise Catalog::Error, "#{fields}已变化，请核对最新试算后再确认"
        end
      end
      adjusted = result.suggestion["actions"] != result.actions
      reason = adjusted || note.present? ? Change.note(note) : REASON
      stamp = Time.current.iso8601(6)
      method = @actor ? "manual" : "auto_service"
      sealed = self.class.note_cipher.encrypt_and_sign(reason, purpose: [ @order.id, @item.fetch("refund_no") ].to_json)
      @item.merge!(result.actions)
      @item.merge!("status" => "approved", "decision" => method, "responsibility" => @facts.fetch("party"),
        "suggested_cents" => result.suggestion.dig("actions", "amount_cents"),
        "suggestion" => result.suggestion.merge("calculated_at" => stamp),
        "reviewed_at" => stamp, "review_note" => sealed, "evidence_ids" => [],
        "approval" => { "method" => method, "approved_at" => stamp, "adjusted" => adjusted, "actions" => result.actions })
      @item["reviewer_id"] = @actor.id if @actor
      @order.save!
      Log.record!(source: @actor ? "admin" : "system", actor: @actor, target: @order, category: "appointment",
        action: "appointment.refund_approved", details: { order_no: @order.order_no, reason: @facts["reason"],
          party: @facts["party"], cents: @item["amount_cents"], adjusted: adjusted, version: @order.lock_version })
      @item
    end

    private

    def verifier = Rails.application.message_verifier("appointment-refund-review")

    def verify_original!(approved)
      raise Catalog::Error, "本笔已办理或申请已变化，请刷新原单" unless @item && @item["status"] == (approved ? "approved" : "requested") &&
        !@item["attempted"] && @item["approval"].present? == approved && @item["decision"].in?(%w[manual auto_service])
      verify_case!
    end

    public def verify_case!
      order = @order
      raise Catalog::Error, "仅办理原预约未开始的取消全退" unless order.status == "cancelled" && !order.completed_at &&
        !order.fulfillment["started_at"] && !order.taker_id && order.details.dig("unfulfilled", "reason") == @facts["reason"] &&
        @facts["closed_at"].present? && @facts["requested_at"].present? && @item["requested_at"].present? && Cancellation::LABELS.key?(@facts["reason"]) && @facts["reason"] == @item["reason"] &&
        Cancellation::PARTIES.key?(@facts["party"]) && (@facts["party"] == "unknown" || @facts["basis"].present?) &&
        order.checkout&.fetch("choice", nil).in?(%w[none member coupon])
      raise Catalog::Error, "请核对取消发起人和原单承接账号" unless valid_parties?
      raise Catalog::Error, "请先核实本单未结的投诉、争议或风险" if disputed?
      verify_receipt!
      Settlement.new(order).verify_settled!
    end

    def valid_parties?
      buyer = @order.user_id
      return false if [ @facts["taker_user_id"], @order.assignment["taker_user_id"] ].include?(buyer)
      if @facts["taker_id"]
        worker = Taker.lock.find_by(id: @facts["taker_id"])
        return false unless worker && worker.user_id != buyer && worker.user_id == @facts["taker_user_id"]
      end
      if @facts["initiator_type"] == "user"
        @facts["initiator_id"] == buyer && (Cancellation::REASONS.key?(@facts["reason"]) ||
          (@facts["reason"] == "declined" && @order.details.dig("change", "state") == "refund"))
      else
        @facts["initiator_type"] == "admin" && @facts["initiator_id"].present? && @facts["note"].present? &&
          @facts["reason"].in?(Change::REASONS.keys + %w[cancel_before_start absent])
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

    def disputed?
      %w[complaints disputes risks].any? do |key|
        entries = @order.details[key]
        entries = entries.values if entries.is_a?(Hash) && !entries.key?("status")
        Array.wrap(entries).any? do |item|
          !item.is_a?(Hash) || !(item["closed_at"] || item["withdrawn_at"] || item["status"].in?(%w[withdrawn rejected success cancelled closed]))
        end
      end
    end

    def compensation
      facts = @order.details
      return "已有补偿记录，另行核实" if facts["compensations"].present? || facts["compensation"].present?
      return "到场情况另核补偿" if facts["arrival_history"].present?
      "补偿另核，不扣用户退款"
    end
  end
end
