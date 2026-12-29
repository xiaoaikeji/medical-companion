module Api
  module MiniProgram
    module AppointmentSubmission
      class InvalidAppointmentInput < StandardError; end
      class InvalidAppointmentResult < StandardError; end

      private

      # Instrumentation runs before controller callbacks. Only filter this request:
      # the global filter is also used for persisted administrative audit reasons.
      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:reason|description|note|content|key)\z/i ])
        super
      end

      # A public number only locates the original order. The service rechecks
      # the session and buyer under its own locks. Keep them through encoding.
      def submit_appointment(invalid:, unavailable:)
        with_appointment_request(invalid: invalid, unavailable: unavailable) do |session, scope, body, number|
          Order.transaction(requires_new: true) do
            id = scope.pick(:id) || raise(Patients::Denied)
            result = yield session, id, body
            unless result.is_a?(Hash) && appointment_integer?(result[:version]) && scope.exists?(id: id, lock_version: result[:version])
              raise InvalidAppointmentResult
            end

            ActiveSupport::JSON.encode(result.merge(number: number))
          end
        end
      end

      def with_appointment_request(invalid:, unavailable:)
        body = appointment_json!
        number = request.path_parameters[:number]
        return head :not_found unless appointment_number?(number)

        scope = Order.appointments.where(user_id: @user.id, order_no: number)
        session = Patients::Session.new(app: @app, token: session_token)
        encoded = Order.uncached { yield session, scope, body, number }
        render json: encoded
      rescue InvalidAppointmentInput
        render_error(:bad_request, invalid, "请核对预约提交内容")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidAppointmentResult, Catalog::Error, Payments::Error, Marketing::Pending, ActiveRecord::StaleObjectError,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, KeyError, TypeError, ArgumentError, JSON::GeneratorError
        render_error(:conflict, unavailable, "暂时无法办理，请刷新原预约后核对")
      end

      def appointment_json!
        raise InvalidAppointmentInput unless request.media_type == "application/json" && request.query_string.empty?
        # Read the original JSON so duplicate keys and null array members
        # cannot be silently lost during parameter normalization.
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidAppointmentInput unless body.is_a?(Hash) && appointment_integer?(body["version"])
        body
      rescue JSON::ParserError
        raise InvalidAppointmentInput
      end

      def appointment_fields!(body, *fields)
        raise InvalidAppointmentInput unless body.keys.sort == [ "version", *fields ].sort
      end

      def appointment_integer?(value, minimum = 0)
        value.is_a?(Integer) && value.between?(minimum, AccountPagination::MAX_SAFE_INTEGER)
      end

      def appointment_number?(value)
        value.is_a?(String) && BusinessNumber::FORMAT.match?(value)
      end

      def appointment_time!(value)
        raise InvalidAppointmentResult unless value.is_a?(Time)
        value.utc.iso8601(3)
      end

      def appointment_answer!(body, choices)
        decision = body["decision"]
        raise InvalidAppointmentInput unless choices.include?(decision)
        if decision == "agree"
          appointment_fields!(body, "decision", "confirmed_duplicates")
          entries = body["confirmed_duplicates"]
          raise InvalidAppointmentInput unless entries.is_a?(Array) && entries.all? { |item| appointment_duplicate?(item) }
          duplicates = entries.map(&:symbolize_keys)
        else
          appointment_fields!(body, "decision")
          duplicates = []
        end
        [ decision.to_sym, duplicates ]
      end

      def appointment_duplicate?(item)
        item.is_a?(Hash) && item.keys.sort == %w[number order_id version] &&
          appointment_integer?(item["order_id"], 1) && appointment_number?(item["number"]) && appointment_integer?(item["version"])
      end

      # Matching checks overlap and availability. Before returning or accepting
      # a list, bind each version and public number to this buyer and patient.
      def verify_appointment_duplicates!(id, duplicates)
        raise InvalidAppointmentResult unless duplicates.is_a?(Array) &&
          duplicates.all? { |item| item.is_a?(Hash) && appointment_duplicate?(item.stringify_keys) }
        return if duplicates.empty?

        source = Order.appointments.where(user_id: @user.id)
        original = source.select(:patient_id, :service_id).find(id)
        records = source.where(patient_id: original.patient_id, service_id: original.service_id, id: duplicates.pluck(:order_id))
          .where.not(id: id).order(:id).lock("FOR SHARE NOWAIT").pluck(:id, :order_no, :lock_version)
        raise InvalidAppointmentResult unless records == duplicates.map { |item| item.values_at(:order_id, :number, :version) }
      end

      def appointment_receipt!(id, offer)
        start, deadline = offer.values_at(:start_at, :reply_due_at)
        raise InvalidAppointmentResult unless appointment_integer?(offer[:taker_id], 1) && offer[:nickname].is_a?(String) &&
          offer[:nickname].present? && offer[:difference].eql?(0) && start.is_a?(Time) && deadline.is_a?(Time) &&
          deadline > Time.current && deadline <= start
        verify_appointment_duplicates!(id, offer[:duplicates])
        offer.slice(:version, :taker_id, :nickname, :difference, :duplicates)
          .merge(start_at: appointment_time!(start), reply_due_at: appointment_time!(deadline))
      end
    end
  end
end
