module Appointments
  class OvertimeRules
    class ExistingConflict < Catalog::Error; end

    attr_reader :person, :ledger

    def initialize(order)
      @order = order
      @fact = PatientOrders.facts(order)
      raise Catalog::Error, "请核实原服务和承接轮次" unless @fact.eligible && order.status == "in_service" &&
        order.user.status == "active" && !order.patient.deleted_at && order.fulfillment["started_at"] &&
        order.fulfillment["state"] == "started" && order.fulfillment["scope"] == scope &&
        order.assignment.dig("handover", "status") != "manual"

      @person = Taker.live.lock.find_by!(id: order.taker_id, user_id: @fact.taker_user_id, status: [ 1, 4 ])
      User.lock("FOR SHARE NOWAIT").find_by!(id: @person.user_id, status: "active")
      @ledger = OvertimeLedger.new(order)
    end

    def quote(minutes, except: nil)
      rule = @order.snapshot["overtime"]
      unit, cents = rule.values_at("unit_minutes", "unit_cents") if rule.is_a?(Hash)
      unless [ unit, cents ].all? { |value| value.is_a?(Integer) && value.positive? }
        raise Catalog::Error, "本单没有可核实的成交加时规则"
      end
      raise Catalog::Error, "请核对所需分钟" unless minutes.is_a?(Integer) && minutes.positive?

      units = (minutes + unit - 1) / unit
      duration, payable = units * unit, cents * units
      unless duration <= 2**31 - 1 && payable <= 2**31 - 1
        raise Catalog::Error, "加时时长或补款超出范围"
      end
      ledger.clear!(except: except)
      check_window!(duration)
      from = ledger.expected_end
      raise Catalog::Error, "延长时段已过，请人工核实" if from + duration.minutes <= Time.current

      { "minutes" => duration, "unit_minutes" => unit, "unit_cents" => cents, "units" => units,
        "payable" => payable, "start_at" => from.iso8601(6), "end_at" => (from + duration.minutes).iso8601(6),
        "binding" => self.class.binding_key(@order) }
    end

    def check_window!(addition = 0)
      validate_window!(addition)
    rescue Catalog::Error => error
      # A conflict affecting only the proposed time leaves the original alone.
      begin
        validate_window!(0)
      rescue Catalog::Error => existing
        raise ExistingConflict, "原服务需客服核实，#{existing.message}"
      end
      raise error
    end

    def self.binding_key(order)
      Checkout.fingerprint([ PatientOrders.fulfillment_scope(order), order.fulfillment["started_at"], order.item["code"], order.item["duration"] ].to_json)
    end

    def verify!(row) = self.class.verify_segment!(@order, row)

    def self.verify_segment!(order, row)
      agreement = row.checkout.fetch("agreement")
      plan = agreement.fetch("plan")
      unless row.supplement? && row.parent_order_id == order.id &&
          %w[user_id app_id patient_id service_id area_id hospital_id].all? { |key| row[key] == order[key] } &&
          row.checkout["choice"] == "overtime" && row.checkout["parent_id"] == order.id &&
          row.checkout["worker_id"] == order.taker_id && agreement.dig("buyer", "id") == order.user_id &&
          agreement.dig("worker", "id") == order.assignment["taker_user_id"] && plan["binding"] == binding_key(order) &&
          row.payable == plan["payable"] && row.details["extra_minutes"] == plan["minutes"] &&
          row.scheduled_at == Time.zone.iso8601(plan["start_at"]) && row.checkout["fingerprint"] == agreement["key"]
        raise Catalog::Error, "补款与原安排不一致，请核实"
      end
      plan
    end

    private

    def validate_window!(addition)
      Settlement.new(@order).verify_settled!(redeemed: true)
      ServiceWindow.new(@order, person).check!(extra_minutes: ledger.minutes + addition)
    end

    def scope
      PatientOrders.fulfillment_scope(@order, @fact)
    end
  end
end
