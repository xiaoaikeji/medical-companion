module Api
  module MiniProgram
    class AppointmentMaterialsController < BaseController
      include AppointmentSubmission
      include PatientDocumentInput
      wrap_parameters false

      Materials = ::Appointments::Materials
      Access = Patients::OrderAccess

      def review
        handle(:review) do |state, ticket|
          confirmation = cipher.encrypt_and_sign({ ticket: ticket }, purpose: purpose(state), expires_in: 20.minutes)
          state.merge(confirmation: confirmation)
        end
      end

      def supply
        handle(:supply) do |state, _ticket|
          raise InvalidAppointmentResult unless state[:can_supply] && state[:missing].include?(@type)
          Materials.supply!(@session, @order.id, version: state[:version], patient_version: state[:patient_version],
            type: @type, value: @body.fetch(@field.to_s))
          after = readback!(state)
          raise InvalidAppointmentResult unless after[:patient_version] > state[:patient_version] &&
            !after[:missing].include?(@type) && after[:authorized] == state[:authorized]

          receipt(after).merge(saved: true)
        end
      end

      def consent
        handle(:consent) do |state, ticket|
          allow = @body.fetch("allow")
          applicable = allow ? state[:pending] - state[:missing] : state[:authorized]
          raise InvalidAppointmentResult unless ticket.present? && state[:assignee] && applicable.include?(@type)
          @access.decide!(@order.id, type: @type, allow: allow, ticket: ticket)
          after = readback!(state)
          expected = allow ? state[:authorized] + [ @type ] : state[:authorized] - [ @type ]
          raise InvalidAppointmentResult unless after[:patient_version] == state[:patient_version] && after[:authorized] == expected

          receipt(after).merge(allowed: allow)
        end
      end

      private

      def handle(stage)
        number = request.path_parameters[:number]
        return head :not_found unless appointment_number?(number)
        input!(stage)
        @session = Patients::Session.new(app: @app, token: session_token)
        @access = Access.new(@session)
        encoded = @session.transaction do |buyer, identity|
          raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id
          scope = Order.appointments.where(user_id: buyer.id, order_no: number)
          @patient = Patient.active.lock.find_by!(id: scope.pick(:patient_id), user_id: buyer.id)
          @order = scope.lock.find_by!(patient_id: @patient.id)
          state, ticket = current!
          # Never mint a replacement for the ticket the owner actually reviewed.
          ticket = submitted_ticket!(state) unless stage == :review
          ActiveSupport::JSON.encode(yield(state, ticket))
        end
        render json: encoded
      rescue InvalidAppointmentInput
        render_error(:bad_request, "invalid_materials", "请核对预约和本次材料")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue Patients::Registry::Stale, InvalidAppointmentResult, Catalog::Error, ActiveSupport::MessageEncryptor::InvalidMessage,
          ActiveRecord::StaleObjectError, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, KeyError, TypeError, ArgumentError
        render_error(:conflict, "materials_changed", "请重新核对原预约、档案和材料清单")
      rescue Patients::Conflict => error
        render_error(:unprocessable_content, "invalid_materials", error.message)
      end

      def input!(stage)
        if stage == :review
          raise InvalidAppointmentInput unless request.query_string.empty? && request.raw_post.to_s.empty? && request.request_parameters.empty?
          return
        end

        @body = appointment_json!
        confirmation = @body["confirmation"]
        base = %w[confirmation patient_id patient_version]
        raise InvalidAppointmentInput unless confirmation.is_a?(String) && confirmation.bytesize.between?(1, 8192) &&
          appointment_integer?(@body["patient_id"], 1) && appointment_integer?(@body["patient_version"])
        if stage == :supply
          @field = document_field(@body)
          raise InvalidAppointmentInput unless @field
          @type = Patient::DOCUMENTS.key(@field)
          appointment_fields!(@body, *base, @field.to_s)
        else
          appointment_fields!(@body, *base, "type", "allow")
          @type = @body["type"]
          raise InvalidAppointmentInput unless Patient::DOCUMENTS.key?(@type) && [ true, false ].include?(@body["allow"])
        end
      end

      # Recheck the actual checklist and round. A missing item can be supplied
      # before acceptance, but a grant requires a live accepted assignee.
      def current!
        data = Materials.current(@order)
        open = Materials.open?(@order)
        raise Patients::Denied unless data && data["confirmed_at"].present? && (open || @order.status == "in_service")
        required, view = data.values_at("required_documents", "view_documents")
        raise InvalidAppointmentResult unless Access.types?(required) && required.any? && Access.types?(view) && (view - required).empty?

        if @order.assignment["status"] == "accepted"
          review = @access.review(@order.id)
          missing, pending, allowed, ticket = review.fetch_values(:missing, :pending, :authorized, :ticket)
          if view.any?
            nickname = Taker.live.where(id: @order.taker_id).pick(:nickname)
            raise Patients::Denied unless nickname.present?
            assignee = { id: @order.taker_id, nickname: nickname }
          end
        else
          raise Patients::Denied unless open && data["authorized_documents"] == []
          missing = required.reject { |type| @patient.public_send(Patient::DOCUMENTS.fetch(type)).present? }
          pending, allowed = view, []
        end

        if open
          progress = Materials.owner_progress(@session, @order.id)
          expected = if missing.any?
            "missing"
          elsif pending.any?
            assignee ? "consent" : "waiting"
          else
            "ready"
          end
          raise InvalidAppointmentResult unless progress.values_at(:required, :missing, :pending, :progress) == [ required, missing, pending, expected ]
        end
        state = { number: @order.order_no, version: @order.lock_version, patient_id: @patient.id,
          patient_version: @patient.lock_version, required: required, missing: missing, pending: pending,
          authorized: allowed, assignee: assignee, can_supply: open && missing.any? }
        [ state, ticket ]
      end

      def receipt(after)
        after.slice(:number, :version, :patient_id, :patient_version).merge(type: @type)
      end

      def readback!(before)
        @order.reload
        @patient.reload
        current = current!.first
        raise InvalidAppointmentResult unless current[:version] > before[:version] && current[:patient_id] == before[:patient_id]
        current
      end

      def cipher
        secret = Rails.application.key_generator.generate_key("mini-program appointment material review v1", 32)
        ActiveSupport::MessageEncryptor.new(secret, cipher: "aes-256-gcm", serializer: :json, url_safe: true)
      end

      def purpose(state)
        [ @app.id, @identity.id, @user.id, @order.id, state ].to_json
      end

      def submitted_ticket!(state)
        raise InvalidAppointmentResult unless @body.slice("version", "patient_version", "patient_id").all? { |k, v| state[k.to_sym] == v }
        reviewed = cipher.decrypt_and_verify(@body["confirmation"], purpose: purpose(state)) || raise(InvalidAppointmentResult)
        reviewed.fetch("ticket")
      end
    end
  end
end
