module Api
  module MiniProgram
    module AppointmentIntakeInput
      include AppointmentCheckoutFields

      VALUES = %w[service_id service_version patient_id patient_version area_id hospital_id hospital_name address at
        selected_skill_ids requested_taker_id contact emergency_contact accept_coordination].freeze

      private

      # Filter the whole draft, including rejected fields, before instrumentation.
      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:values|selection|duplicate|address|hospital_name|bucket)(?:\z|\[|%5b)/i ])
        super
      end

      def intake_input!(stage)
        raise InvalidAppointmentInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        fields = %w[key values duplicate]
        fields << "selection" unless stage == :options
        fields << "confirmation" if stage == :create
        require_fields!(body, fields)
        @key, @duplicate, @confirmation = body.values_at("key", "duplicate", "confirmation")
        raise InvalidAppointmentInput unless request_key?(@key) && (stage != :create || confirmation?(@confirmation))
        unless @duplicate.nil?
          require_fields!(@duplicate, %w[key confirmation])
          raise InvalidAppointmentInput unless request_key?(@duplicate["key"]) && @duplicate["key"] != @key && confirmation?(@duplicate["confirmation"])
        end
        @values = appointment_values!(body["values"])
        return if stage == :options

        if @values[:accept_coordination]
          raise InvalidAppointmentInput unless body["selection"].nil?
        else
          @selection = checkout_selection!(body["selection"])
        end
      rescue JSON::ParserError, ArgumentError
        raise InvalidAppointmentInput
      end

      def appointment_values!(values)
        require_fields!(values, VALUES)
        raise InvalidAppointmentInput unless %w[service_id patient_id area_id].all? { |field| appointment_integer?(values[field], 1) } &&
          %w[service_version patient_version].all? { |field| appointment_integer?(values[field]) } &&
          %w[requested_taker_id hospital_id].all? { |field| values[field].nil? || appointment_integer?(values[field], 1) } &&
          values.values_at("hospital_id", "hospital_name", "address").compact.one? &&
          (values["hospital_name"].nil? || text_field?(values["hospital_name"])) && (values["address"].nil? || text_field?(values["address"])) &&
          [ true, false ].include?(values["accept_coordination"])
        skills = values["selected_skill_ids"]
        raise InvalidAppointmentInput unless skills.is_a?(Array) && skills.all? { |id| appointment_integer?(id, 1) } && skills.uniq == skills
        contact!(values["contact"])
        contact!(values["emergency_contact"]) unless values["emergency_contact"].nil?
        at = values["at"]
        unless at.nil?
          raise InvalidAppointmentInput unless at.is_a?(String) && /\A\d{4}-\d\d-\d\dT\d\d:\d\d:00\.000Z\z/.match?(at)
          time = Time.iso8601(at)
          raise InvalidAppointmentInput unless time.utc.iso8601(3) == at
          values["at"] = time.in_time_zone
        end
        values.deep_symbolize_keys
      end

      def contact!(contact)
        require_fields!(contact, %w[name phone])
        raise InvalidAppointmentInput unless contact.values.all? { |value| text_field?(value) }
      end

      def request_key?(value) = value.is_a?(String) && /\A[a-zA-Z0-9_-]{1,64}\z/.match?(value)
    end
  end
end
