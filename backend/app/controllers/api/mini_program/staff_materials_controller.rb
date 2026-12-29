module Api
  module MiniProgram
    class StaffMaterialsController < BaseController
      include StaffOrderAccess
      wrap_parameters false

      Access = Patients::OrderAccess
      Orders = ::Appointments::PatientOrders

      def show
        staff_request do
          query = request.query_parameters
          raw = query["version"]
          unless request.request_parameters.empty? && request.raw_post.to_s.empty? && query.keys == [ "version" ] &&
              raw.is_a?(String) && /\A(?:0|[1-9]\d{0,15})\z/.match?(raw) &&
              !request.query_string.include?("&") && appointment_integer?(raw.to_i)
            raise InvalidAppointmentInput
          end
          with_assignment(raw.to_i) { |reference, state| reference.merge(state) }
        end
      end

      # Explicit, one item at a time. A GET, HEAD, preload or session renewal
      # must never fetch a document or trigger a view on the person's behalf.
      def read
        staff_request do
          body = appointment_json!
          appointment_fields!(body, "type")
          type = body["type"]
          raise InvalidAppointmentInput unless Patient::DOCUMENTS.key?(type)
          with_assignment(body["version"], reading: true) do |reference, state, order|
            raise Patients::Denied unless state[:authorized].include?(type)
            value = Access.new(@staff).read!(order.id, type: type, attempt: @attempt, version: body["version"])
            unless staff_text?(value) && value.length <= 32 && !value.match?(/[[:cntrl:]]/) &&
                value == Patient.active.where(id: order.patient_id, user_id: order.user_id).pick(Patient::DOCUMENTS.fetch(type))
              raise InvalidAppointmentResult
            end
            reference.merge(type: type, value: value)
          end
        end
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :value, :id_number, :insurance_number ])
        super
      end

      def with_assignment(version, reading: false)
        @staff.transaction do |actor, proof|
          raise Patients::Denied unless actor.id == @user.id
          mode = reading ? "FOR UPDATE NOWAIT" : "FOR SHARE NOWAIT"
          order = Order.appointments.lock(mode).find_by!(id: target!.id, order_no: @number)
          fact = Orders.facts(order)
          raise Patients::Denied unless fact.eligible && fact.ended_at.nil? && fact.attempt_no == @attempt &&
            fact.taker_user_id == actor.id && order.assignment["handover"].nil? && order.assignment["ended_at"].nil?
          person = Taker.live.lock("FOR SHARE NOWAIT").find_by!(id: fact.taker_id, user_id: actor.id, status: [ 1, 4 ])
          raise Patients::Denied unless ::Appointments::InvitationAccess.verified?(proof, person)
          User.lock("FOR SHARE NOWAIT").find_by!(id: fact.user_id, status: "active")
          ::Appointments::Completion.verify_round!(order) if order.fulfillment.present? || order.status == "in_service"
          raise Patients::Conflict unless fact.version == version

          reference = { number: @number, attempt_no: @attempt, version: version }
          ActiveSupport::JSON.encode(yield(reference, visibility(order, fact), order))
        end
      end

      # Never select a number to form the checklist. Recompute the pending
      # subset because a revocation during service can outlive the start check.
      def visibility(order, fact)
        patient = Patient.active.select(:id, *Patient::REVISIONS.values).lock("FOR SHARE NOWAIT")
          .find_by!(id: fact.patient_id, user_id: fact.user_id)
        data = fact.materials
        return { confirmed: false, authorized: [], pending: [] } if data.nil?
        raise Patients::Denied unless data.is_a?(Hash) && data["scope"] == fact.scope
        required, view, grants, revisions = data.values_at("required_documents", "view_documents", "authorized_documents", "revisions")
        unless [ required, view, grants ].all? { |types| Access.types?(types) } &&
            (view - required).empty? && (grants - view).empty? && revisions.is_a?(Hash)
          raise Patients::Denied
        end
        if data.key?("confirmed_at")
          raise Patients::Denied unless data["confirmed_at"].is_a?(String) && Time.iso8601(data["confirmed_at"]) <= Time.current
        else
          raise Patients::Denied unless required.empty? && order.snapshot["requires_presence"] == true && order.snapshot["required_documents"] == []
        end
        authorized = grants.select do |type|
          data["assignment"] == fact.assignment_key && revisions[type.to_s].eql?(patient[Patient::REVISIONS.fetch(type)]) &&
            Patient.active.where(id: patient.id).where.not(Patient::DOCUMENTS.fetch(type) => nil).exists?
        end
        { confirmed: true, authorized: authorized, pending: view - authorized }
      end
    end
  end
end
