module Appointments
  # The authenticated account and persisted calendars are the only sources of
  # identity and availability. No controller accepts a price or staffing verdict.
  class Intake
    FIELDS = %i[service_id service_version patient_id patient_version area_id hospital_id hospital_name address at
      selected_skill_ids requested_taker_id contact emergency_contact accept_coordination].freeze
    class Invalid < StandardError; end

    class Duplicate < Invalid
      attr_reader :orders, :ticket

      def initialize(orders, ticket)
        @orders, @ticket = orders, ticket
        super("已有相同时段的预约，请查看原单后确认是否另约一笔")
      end
    end

    def initialize(session)
      raise Patients::Denied unless session.is_a?(Patients::Session)

      @session = session
    end

    def options(key:, values:, duplicate_ticket: nil)
      process(key, values, duplicate_ticket, selection: :options)
    end

    def preview(key:, values:, duplicate_ticket: nil, **choice)
      process(key, values, duplicate_ticket, selection: Pricing.select(**choice))
    end

    def record!(key:, values:, duplicate_ticket: nil, ticket: nil)
      process(key, values, duplicate_ticket, ticket: ticket)
    end

    def self.verify_mobile!(buyer)
      required = Setting.lock("FOR SHARE").find_by(key: "booking")&.settings&.fetch("verify_mobile", nil)
      raise Invalid, "请先核对预约设置中的手机号验证要求" unless [ true, false ].include?(required)
      raise Invalid, "请先验证下单账号的手机号" if required && buyer.verified_mobile.blank?
    end

    private

    def process(key, values, duplicate_ticket, selection: nil, ticket: nil)
      raise Invalid unless key.is_a?(String) && key.match?(/\A[a-zA-Z0-9_-]{1,64}\z/)
      raise Invalid unless values.is_a?(Hash) && (values.keys - FIELDS).empty?

      @session.transaction do |buyer, identity|
        digest = fingerprint(values)
        prior = Order.lock.find_by(user_id: buyer.id, idempotency_key: key)
        if prior
          raise Invalid, "提交内容已变化" unless prior.request_digest == digest
          raise Invalid, "该次预约已提交，请查看原单" if selection
          if ticket && (!ticket.is_a?(String) || prior.checkout&.fetch("fingerprint") != Checkout.fingerprint(ticket))
            raise Invalid, "该提交编号已用于其他选择"
          end
          next prior
        end
        context = [ "intake", Digest::SHA256.hexdigest(key), digest ]
        preview = selection.present?
        selection ||= Pricing.decode(ticket, buyer, context) if ticket
        Pricing.lock_rules!

        self.class.verify_mobile!(buyer)

        patient = Patient.active.lock.find_by!(user_id: buyer.id, id: Directory.id(values[:patient_id]))
        service = Service.lock("FOR SHARE").find(Directory.id(values[:service_id]))
        unless service.lock_version == values[:service_version] && patient.lock_version == values[:patient_version]
          raise Invalid, "项目或家庭档案已变化，请重新确认"
        end

        details = ordinary_details(values, service, identity.app)
        redemption = selection == :options || selection&.card? || false
        slot = checked_slot(values, buyer, patient, service, redemption: redemption, exclusive: !preview)
        duplicates = slot.fetch(:duplicates)
        if duplicates.any?
          proof = [ buyer.id, digest, duplicates.map { |d| d.values_at(:order_id, :version) } ]
          verifier = Rails.application.message_verifier("appointment-duplicate")
          request_id = Digest::SHA256.hexdigest(key)
          previous = verifier.verified(duplicate_ticket) if duplicate_ticket.is_a?(String)
          unless previous.is_a?(Array) && previous.first == proof && previous.last != request_id
            raise Duplicate.new(duplicates, verifier.generate([ proof, request_id ]))
          end
        end
        state, snapshot = slot.values_at(:state, :snapshot)
        if state == "coordinating"
          details["assignment"]["coordination"] = { "state" => "waiting", "note" => "原时段无人可接，下单人同意协调" }
        end
        reject_document_copies!(patient, [ key, details, snapshot ])
        if state == "coordinating"
          raise Invalid, "可接情况已变化，请重新确认协调申请" if ticket
          next :coordinating if preview
          attributes = { status: state, payable: 0, priced: false, scheduled_at: values[:at], details: details }
        else
          raise Invalid, "请先试算并确认本单费用与权益" unless selection
          pricing = Pricing.new(buyer, service, service.price, values[:at], context, worker: slot[:worker])
          next pricing.options if selection == :options
          quote = pricing.quote(selection, expected: ticket)
          next quote if preview

          checkout = Checkout.new(quote, values[:at], values[:requested_taker_id])
          attributes = checkout.attributes(details, service.duration)
        end
        row = insert_order!(idempotency_key: key, request_digest: digest,
          user: buyer, app: identity.app, service: service, patient: patient, area_id: slot[:area_id], hospital_id: slot[:hospital_id],
          payment_status: "unpaid", refund_status: "none", snapshot: snapshot, **attributes)
        checkout&.reserve!(row)
        Log.record!(source: "user", category: "appointment", action: "appointment.record", actor: buyer, target: row,
          details: { order_no: row.order_no, app_id: row.app_id, status: row.status, payable: row.amount_due })
        row
      end
    end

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

    def checked_slot(values, buyer, patient, service, redemption:, exclusive:)
      at = values[:at]
      pending = at.nil? && values.key?(:at) && service.location_type == "hospital"
      unless pending || (at.is_a?(Time) && at.sec.zero? && at.subsec.zero?)
        raise Invalid, "请核对预约时间"
      end
      requested = values[:requested_taker_id]
      unless requested.nil?
        raise Invalid unless requested.is_a?(Integer) && Directory.id(requested)
        person = Taker.live.lock(exclusive ? "FOR UPDATE" : "FOR SHARE").find_by(id: requested)
        raise Invalid, "请重新选择服务人员" unless person
        raise Invalid, "下单人不能承接自己的订单" if person.user_id == buyer.id
      end
      unless [ true, false ].include?(values.fetch(:accept_coordination, false))
        raise Invalid, "请确认是否需要客服协调"
      end
      selected = values.fetch(:selected_skill_ids, [])
      area_id = Directory.id(values[:area_id])
      raise Invalid unless area_id && selected.is_a?(Array) && selected.all? { |id| id.is_a?(Integer) }
      hospital_id = Directory.id(values[:hospital_id])
      manual = values[:hospital_name]
      raise Invalid if values[:hospital_id] && !hospital_id
      raise Invalid if service.location_type == "home" && (hospital_id || manual)
      raise Invalid if service.location_type == "hospital" && !hospital_id && manual.blank?
      # With explicit consent check the whole pool as well. A different
      # available worker is never substituted for the requested one.
      check_all = requested && at && values[:accept_coordination] == true
      matches = Matching.new(buyer_id: buyer.id, patient_id: patient.id, service: service).call(
        at: at, area_id: area_id, hospital_id: hospital_id, manual: manual, address: values[:address],
        requested: (requested unless check_all), selected: selected, exclusive: exclusive, redemption: redemption)
      if check_all && matches.people.any? && matches.people.none? { |person| person.id == requested }
        raise Matching::Conflict, "指定的服务人员不可约，请换人或改期"
      end
      result, area, campus = matches.terms, matches.area, matches.campus
      if at && matches.people.empty?
        raise Invalid, "该时段暂时无人可接，可改时间或提交客服协调，暂不收费" unless values[:accept_coordination] == true
        state = "coordinating"
      else
        raise Invalid, "预约条件已变化，请重新确认安排" if values[:accept_coordination]
        state = "pending_payment"
      end
      snapshot = {
        "item" => result.slice("name", "code", "version", "duration", "price", "base_price", "price_source", "notice"),
        "patient" => { "name" => patient.name }, "location" => { "area" => area.full_path,
          "type" => service.location_type, "hospital" => campus&.name || manual&.strip },
        "required_documents" => service.rules.fetch("required_documents", []),
        "skill_requirements" => result.fetch("skill_requirements"), "selected_skill_ids" => selected,
        "feedback_required" => service.rules.fetch("feedback_required", false),
        "requires_presence" => service.rules["requires_presence"], "overtime" => result["overtime"]&.slice("unit_minutes", "unit_cents"),
        "discounts" => []
      }
      { state: state, worker: (matches.people.first if requested), duplicates: matches.duplicates,
        snapshot: snapshot, area_id: result.fetch("area_id"), hospital_id: campus&.id }
    end

    def ordinary_details(values, service, app)
      data = { "contact" => contact(values[:contact]), "source" => Order.origin_for(app),
        "assignment" => { "requested_taker_id" => values[:requested_taker_id] }.compact }
      data["emergency_contact"] = contact(values[:emergency_contact]) if service.rules["emergency_contact_required"]
      data["hospital_name"] = plain_text(values[:hospital_name], 100) if values[:hospital_name]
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
