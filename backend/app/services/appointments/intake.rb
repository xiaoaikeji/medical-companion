module Appointments
  # Internal only. No controller accepts an assessment, buyer, app, price,
  # order number or lifecycle state. The booking workflow must supply the
  # locked assessment. Without it, this boundary cannot open a real order.
  class Intake
    Assessment = Data.define(:result, :candidate_id, :commitments)
    FIELDS = %i[service_id service_version patient_id patient_version area_id hospital_id address at
      selected_skill_ids requested_taker_id contact emergency_contact accept_coordination].freeze
    class Invalid < StandardError; end

    def initialize(session, source: nil)
      raise Patients::Denied unless session.is_a?(Patients::Session)

      @session, @source = session, source
    end

    def record!(key:, values:)
      raise Invalid unless key.is_a?(String) && key.match?(/\A[a-zA-Z0-9_-]{1,64}\z/)
      raise Invalid unless values.is_a?(Hash) && (values.keys - FIELDS).empty?

      @session.transaction do |buyer, identity|
        digest = fingerprint(values)
        prior = Order.lock.find_by(user_id: buyer.id, idempotency_key: key)
        if prior
          raise Invalid, "提交内容已变化" unless prior.request_digest == digest
          next prior
        end
        raise Patients::Denied unless @source

        patient = Patient.active.lock.find_by!(user_id: buyer.id, id: Directory.id(values[:patient_id]))
        service = Service.lock("FOR SHARE").find(Directory.id(values[:service_id]))
        unless service.lock_version == values[:service_version] && patient.lock_version == values[:patient_version]
          raise Invalid, "项目或家庭档案已变化，请重新确认"
        end

        details = ordinary_details(values, service, identity.app)
        slot = checked_slot(values, buyer, patient, service)
        state, snapshot = slot.values_at(:state, :snapshot)
        reject_document_copies!(patient, [ key, details, snapshot ])
        # V1.11 keeps payable non-null. For an unpriced request the placeholder
        # carries no settlement meaning. Only platform-price cases enter here.
        priced = state == "pending_payment"
        row = insert_order!(idempotency_key: key, request_digest: digest,
          user: buyer, app: identity.app, service: service, patient: patient, area_id: slot[:area_id], hospital_id: slot[:hospital_id],
          scheduled_at: values[:at], status: state, payment_status: "unpaid", refund_status: "none", priced: priced,
          payable: priced ? service.price : 0, snapshot: snapshot, details: details)
        Log.record!(source: "user", category: "appointment", action: "appointment.record", actor: buyer, target: row,
          details: { order_no: row.order_no, app_id: row.app_id, status: row.status })
        row
      end
    end

    private

    # A savepoint lets a number collision retry without restarting the locked
    # assessment. Never retry a different unique constraint (e.g. the request key).
    def insert_order!(**attributes)
      created_at = Time.current
      attempts = 0
      begin
        attempts += 1
        Order.transaction(requires_new: true) do
          Order.create!(**attributes, created_at: created_at, order_no: BusinessNumber.generate(created_at))
        end
      rescue ActiveRecord::RecordNotUnique => error
        constraint = error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) if error.cause.is_a?(PG::UniqueViolation)
        raise unless constraint == "index_orders_on_order_no" && attempts < 5

        retry
      end
    end

    def fingerprint(values)
      sorted = values.deep_stringify_keys.sort.to_h.transform_values do |v|
        case v
        when Hash then v.sort.to_h
        when Time, ActiveSupport::TimeWithZone then v.in_time_zone("UTC").iso8601(6)
        else v
        end
      end
      secret = Rails.application.key_generator.generate_key("appointment-request")
      OpenSSL::HMAC.hexdigest("SHA256", secret, sorted.to_json)
    end

    def checked_slot(values, buyer, patient, service)
      at = values[:at]
      raise Invalid, "请核对预约时间" unless at.is_a?(Time) && at.sec.zero? && at.subsec.zero?

      requested = values[:requested_taker_id]
      if requested
        raise Invalid unless requested.is_a?(Integer) && Directory.id(requested)
        person = Taker.live.lock("FOR SHARE").find(requested)
        raise Invalid, "下单人不能承接自己的订单" if person.user_id == buyer.id
      end
      selected = values.fetch(:selected_skill_ids, [])
      area_id = Directory.id(values[:area_id])
      raise Invalid unless area_id && selected.is_a?(Array) && selected.all? { |id| id.is_a?(Integer) }
      raise Invalid if service.location_type == "home" && values[:hospital_id].present?

      campus = Hospital.lock("FOR SHARE").find(Directory.id(values[:hospital_id])) if service.location_type == "hospital"
      area = Area.lock("FOR SHARE").find(campus&.area_id || area_id)
      check = @source.lock_assessment!(buyer: buyer, patient: patient, service: service, at: at, area: area,
        hospital: campus, requested_taker_id: requested, selected_skill_ids: selected)
      raise Patients::Denied unless check.is_a?(Assessment)

      case check.result
      when :coordinate
        raise Invalid unless values[:accept_coordination] == true && requested.nil? && check.candidate_id.nil?
        state = "coordinating"
      when :platform_price
        candidate = check.candidate_id
        raise Invalid unless candidate.is_a?(Integer) && Directory.id(candidate) && (!requested || candidate == requested)
        staff = { taker_id: candidate, buyer_id: buyer.id, patient_id: patient.id, orders: check.commitments }
        state = "pending_payment"
      else
        raise Patients::Denied
      end
      result = ServiceBooking.check!(service: service, at: at, area_id: area_id, hospital_id: campus&.id,
        address: values[:address], selected_skill_ids: selected, staff: staff)
      snapshot = {
        "item" => result.slice("name", "code", "version", "duration", "price", "base_price", "price_source", "notice"),
        "patient" => { "name" => patient.name }, "location" => { "area" => area.full_path,
          "type" => service.location_type, "hospital" => campus&.name },
        "skill_requirements" => result.fetch("skill_requirements"), "selected_skill_ids" => selected,
        "requires_presence" => service.rules["requires_presence"], "overtime" => result["overtime"]&.slice("unit_minutes", "unit_cents"),
        "discounts" => []
      }
      { state: state, snapshot: snapshot, area_id: result.fetch("area_id"), hospital_id: campus&.id }
    end

    def ordinary_details(values, service, app)
      data = { "contact" => contact(values[:contact]), "source" => Order.origin_for(app),
        "assignment" => { "requested_taker_id" => values[:requested_taker_id] }.compact }
      data["emergency_contact"] = contact(values[:emergency_contact]) if service.rules["emergency_contact_required"]
      if service.location_type == "home"
        data["address"] = plain_text(values[:address], 500)
      elsif values[:address].present?
        raise Invalid, "请选择实际服务院区"
      end
      data
    end

    def contact(value)
      raise Invalid, "请核对本单联系人" unless value.is_a?(Hash) && value.keys.to_set == %i[name phone].to_set

      phone = plain_text(value[:phone], 30)
      raise Invalid, "请核对本单电话" unless phone.match?(/\A\+?\d[\d ()-]*\d\z/) && phone.count("0-9").between?(5, 15)
      { "name" => plain_text(value[:name], 100), "phone" => phone }
    end

    def plain_text(value, limit)
      raise Invalid unless value.is_a?(String) && value.strip.size.between?(1, limit)
      value.strip
    end

    def reject_document_copies!(patient, payload)
      body = payload.to_json.downcase
      raise Invalid if body.match?(/(?<!\d)\d{17}[\dx](?!\d)/)
      Patient::DOCUMENTS.each_value do |field|
        number = patient.public_send(field)
        raise Invalid, "订单不能保存证件号码" if number && body.include?(number.downcase)
      end
    end
  end
end
