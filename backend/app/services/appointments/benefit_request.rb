module Appointments
  class BenefitRequest
    NUMBER = /\ABR[1-9]\d{0,18}X[0-9a-f]{14}\z/
    ACTIONS = { "appointment.benefit_requested" => "申请退分退券", "appointment.benefit_approved" => "核准并办理退分退券",
      "appointment.benefit_rejected" => "驳回退分退券", "appointment.benefit_retried" => "补办退分退券" }.freeze
    STATES = { "requested" => "待审核", "pending" => "待补办", "succeeded" => "已办理", "rejected" => "已驳回" }.freeze

    def self.preview(session, id)
      locked(session, id) do |flow|
        basis = flow.available
        basis.except("version", "revision").merge("ticket" => verifier.generate(basis, purpose: flow.scope))
      end
    end

    def self.request!(session, id, ticket:, reason:)
      locked(session, id) do |flow|
        basis = verifier.verified(ticket, purpose: flow.scope) if ticket.is_a?(String)
        raise Catalog::Error, "请重新核对原单权益" unless basis.is_a?(Hash)
        flow.submit!(basis, Change.note(reason))
      end
    end

    def self.history(session, id)
      locked(session, id) { |flow| flow.history }
    end

    # Share the lock order, never the pass return's application history.
    class Bindings < PassRefundBindings
      def self.latest_request(order) = order.benefit_reviews.last
      private_class_method :latest_request
    end

    def self.locked(session, id)
      Bindings.owned(session, Order.appointments.where(id: Directory.id(id))) do |order, identity|
        yield new(order, identity)
      end
    end

    def self.verifier = Rails.application.message_verifier("appointment-benefit-request")
    private_class_method :locked, :new, :verifier

    def self.key = "benefit_review"
    def self.action = "benefit"
    def self.prefix = "BR"
    def self.purpose(order, item, field) = [ action, order.id, order.user_id, item.fetch("number"), field ].to_json

    def self.note(order, item, field = "reason")
      return unless item["applicant_id"] == order.user_id && item["order_no"] == order.order_no
      RefundReview.note_cipher.decrypt_and_verify(item.fetch(field), purpose: purpose(order, item, field))
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, KeyError, TypeError
      nil
    end

    def self.save!(order, item, actor, action)
      data = order.details[key] ||= { "items" => [] }
      data["items"] << item if action == "requested"
      data["state"] = item.fetch("status")
      order.save!
      staff = actor.is_a?(Admin)
      Log.record!(category: "appointment", source: staff ? "admin" : "user", actor: actor, target: order,
        action: "appointment.#{self.action}_#{action}", details: item.slice("number", "order_no", "status").merge(
          "credited" => item.dig("applied", "points", "credited"), "coupon" => item.dig("applied", "coupon", "action")).compact)
    end

    def initialize(order, identity)
      @order, @identity = order, identity
    end

    def scope = [ @order.id, @order.user_id, @order.order_no ].to_json

    def history
      items.reverse.map do |item|
        raise Patients::Denied unless self.class.note(@order, item)
        result(item)
      end
    end

    def available
      if @order.benefit_reviews.any? { |row| row["status"].in?(%w[requested pending]) }
        raise Catalog::Error, "原单已有待审核或待补办的权益申请"
      end
      basis = { "party" => "unknown" }
      BenefitPlan.new(@order, basis, {}).plan({})
      remaining = basis.dig("points", "remaining")
      coupon = basis["coupon"]
      unless remaining.to_i.positive? || (coupon && !coupon["handled"])
        message = if coupon&.dig("replaced")
          "原券已补发"
        elsif coupon&.dig("reused")
          "退回的券已用于其他订单"
        elsif coupon
          "原券已退回"
        else
          "抵扣积分已处理"
        end
        raise Catalog::Error, "#{message}，本单没有可退权益"
      end
      { "version" => @order.lock_version, "revision" => Checkout.fingerprint(basis.to_json), "points" => remaining,
        "coupon" => coupon&.slice("name", "expired", "handled") }.compact
    end

    def submit!(basis, reason)
      previous = items.find { |item| item["version"] == basis["version"] }
      if previous
        raise Catalog::Error, "请查看已提交的申请" unless self.class.note(@order, previous) == reason
        return result(previous)
      end
      raise Catalog::Error, "原单权益已变化，请重新核对" unless available == basis
      item = basis.merge("number" => "#{self.class.prefix}#{@order.id}X#{SecureRandom.hex(7)}", "status" => "requested",
        "applicant_id" => @order.user_id, "identity_id" => @identity.id, "order_no" => @order.order_no,
        "requested_at" => Time.current.iso8601(6))
      item["reason"] = RefundReview.note_cipher.encrypt_and_sign(reason, purpose: self.class.purpose(@order, item, "reason"))
      self.class.save!(@order, item, @order.user, "requested")
      result(item)
    end

    private

    def items = @order.details.dig(self.class.key, "items") || []

    def result(item)
      item.slice("number", "requested_at", "reviewed_at", "status").merge(
        "credited" => item.dig("applied", "points", "credited"), "coupon" => item.dig("applied", "coupon", "action")).compact
    end
  end
end
