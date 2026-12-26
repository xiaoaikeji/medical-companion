module Appointments
  class PassReturn < BenefitRequest
    NUMBER = /\APR[1-9]\d{0,18}X[0-9a-f]{14}\z/
    ACTIONS = { "appointment.pass_return_requested" => "申请退次", "appointment.pass_return_approved" => "核准并退次",
      "appointment.pass_return_rejected" => "驳回退次" }.freeze
    STATES = { "requested" => "待审核", "succeeded" => "已退回一次", "rejected" => "已驳回" }.freeze

    def self.key = "redemption"
    def self.action = "pass_return"
    def self.prefix = "PR"
    def self.verifier = Rails.application.message_verifier("appointment-pass-return")
    private_class_method :verifier

    def self.locked(session, id)
      PassRefundBindings.owned(session, Order.appointments.where(id: Directory.id(id))) do |order, identity|
        yield new(order, identity)
      end
    end
    private_class_method :locked

    def self.save!(order, item, actor, action)
      data = order.details[key] ||= { "items" => [] }
      if item["progress"] && action == "rejected"
        data.delete("level_review")
      elsif item["progress"]
        data["level_review"] = { "state" => item.dig("applied", "review") || item.dig("approval", "choice") || item["status"],
          "entry_id" => item["entry_id"], "number" => item["number"], "reason" => item["review_note"],
          "reviewer_id" => item["reviewer_id"], "reviewed_at" => item["reviewed_at"] }.compact
        data["level_review"]["state"] = "pending" if action == "requested"
      end
      super
    end

    def available
      raise Catalog::Error, "原单已申请退次或已退回" if items.any? { |item| item["status"] != "rejected" }
      PassReturnPlan.new(@order).facts
    end

    private

    def result(item)
      item.slice("number", "requested_at", "reviewed_at", "status", "name", "group")
    end
  end
end
