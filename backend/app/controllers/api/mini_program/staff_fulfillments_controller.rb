module Api
  module MiniProgram
    class StaffFulfillmentsController < BaseController
      include StaffOrderAccess
      wrap_parameters false

      Flow = ::Appointments::Fulfillment
      Completion = ::Appointments::Completion

      # Fulfillment and Completion open separate authorization transactions
      # around uploads. Check the final write in its own transaction only.
      class StepSession < MiniProgramRole::StaffSession
        def initialize(app:, token:, role_version:, &verify)
          super
          @verify = verify
        end

        def transaction(**options)
          super do |user, proof|
            result = yield user, proof
            preparing = result.is_a?(::Appointments::ArrivalPhoto) ||
              (result.is_a?(Array) && result.any? && result.all? { |upload| upload.is_a?(::Appointments::FeedbackPhoto) })
            @verify.call(result) unless preparing
            result
          end
        end
      end

      def arrival
        perform_step(:arrival) do |session, id, args, body, files|
          appointment_fields!(body, "note", "location", "missing", "reason", "place")
          location = body["location"]
          unless location.nil?
            raise InvalidAppointmentInput unless location.is_a?(Hash) && location.keys.sort == %w[lat lng] &&
              location.values.all? { |v| v.is_a?(Numeric) && v.finite? } && location["lat"].between?(-90, 90) && location["lng"].between?(-180, 180)
            location = location.symbolize_keys
          end
          missing = body["missing"]
          expected = []
          expected << "location" if location.nil?
          expected << "photo" if files.empty?
          raise InvalidAppointmentInput unless staff_text?(body["note"]) && missing.is_a?(Array) &&
            missing.size == expected.size && (expected - missing).empty?
          unless body.values_at("reason", "place").all? { |v| expected.empty? ? v.nil? : staff_text?(v) }
            raise InvalidAppointmentInput
          end
          Flow.check_in!(session, id, **args, note: body["note"], location: location, photo: files.first,
            missing: missing, reason: body["reason"], place: body["place"])
        end
      end

      def contact
        perform_step(:contact) do |session, id, args, body|
          appointment_fields!(body, "result")
          raise InvalidAppointmentInput unless %w[unreachable reached].include?(body["result"])
          Flow.contact!(session, id, **args, result: body["result"])
        end
      end

      def absence
        perform_step(:absence) do |session, id, args, body|
          appointment_fields!(body)
          Flow.report!(session, id, **args)
        end
      end

      def start
        perform_step(:start) do |session, id, args, body|
          appointment_fields!(body, "code")
          code = body["code"]
          raise InvalidAppointmentInput unless code.is_a?(String) && /\A[0-9]{6}\z/.match?(code)
          Flow.verify!(session, id, **args, code: code)
        end
      end

      def completion
        perform_step(:completion) do |session, id, args, body, files|
          appointment_fields!(body, "feedback")
          text = body["feedback"]
          raise InvalidAppointmentInput unless text.nil? || (text.is_a?(String) && !text.include?("\0"))
          Completion.submit_report!(session, id, **args, feedback: text, photos: files)
        end
      end

      def interrupt
        perform_step(:interrupt) do |session, id, args, body|
          appointment_fields!(body, "reason")
          raise InvalidAppointmentInput unless staff_text?(body["reason"])
          Completion.interrupt!(session, id, **args, reason: body["reason"])
        end
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :payload, :photo, :location, :place, :code, :result, :feedback ])
        super
      end

      def perform_step(step)
        staff_request do
          body, files = input!(step)
          id = @staff.transaction { target!.id }
          args = { version: body.fetch("version"), attempt: @attempt }
          receipt = witness = nil
          session = StepSession.new(app: @app, token: session_token, role_version: role_version) do |value|
            next if step == :start && (value.is_a?(Catalog::Error) || value.in?([ :incorrect, :locked, :paused, :conflict, :pass_review ]))
            row = Order.appointments.find(id)
            receipt = receipt!(row, step, value, body)
            witness = stable_fields(row) if files.any?
          end
          # A wrong code, pause or blocked start is a committed outcome.
          # Never wrap this call in an outer transaction or retry a guess.
          outcome = yield session, id, args, body, files
          if step == :start
            case outcome
            when :incorrect
              return render_error(:unprocessable_content, "invalid_start_code", "验证码不正确，请核对后再试")
            when :locked, :paused
              return render_error(:too_many_requests, "start_code_paused", "验码已暂停，请稍后再试")
            when :started
              # The order and round were checked under the service locks.
            else
              raise InvalidAppointmentResult
            end
          end
          raise InvalidAppointmentResult unless receipt
          receipt[:version] = attachment_version!(id, receipt, witness) if files.any?
          receipt
        end
      rescue MediaUpload::Invalid
        render_error(:unprocessable_content, "invalid_staff_image", "请核对现场或反馈图片")
      rescue MediaUpload::Failed
        render_error(:conflict, "staff_action_unavailable", "图片暂时无法保存，请刷新进度后核对")
      end

      def input!(step)
        return [ appointment_json!, [] ] unless request.media_type == "multipart/form-data"
        raise InvalidAppointmentInput unless request.query_string.empty? && step.in?([ :arrival, :completion ])
        fields = request.request_parameters
        names = request.request_parameters_list&.map(&:first)
        raise InvalidAppointmentInput unless names && names.count("payload") == 1 && fields["payload"].is_a?(String)
        files = if step == :arrival
          raise InvalidAppointmentInput unless names.sort == %w[payload photo]
          [ fields["photo"] ]
        else
          raise InvalidAppointmentInput unless names.size > 1 && (names - %w[payload photos[]]).empty? &&
            fields["photos"].is_a?(Array) && fields["photos"].size == names.size - 1
          fields["photos"]
        end
        raise InvalidAppointmentInput unless files.all? { |file| file.is_a?(ActionDispatch::Http::UploadedFile) }
        body = JSON.parse(fields["payload"], allow_duplicate_key: false)
        raise InvalidAppointmentInput unless body.is_a?(Hash) && appointment_integer?(body["version"])
        [ body, files ]
      rescue JSON::ParserError
        raise InvalidAppointmentInput
      end

      def stable_fields(row)
        Digest::SHA256.hexdigest(row.attributes.except("lock_version", "updated_at").to_json)
      end

      # Active Storage touches the parent just before commit. After that
      # deferred write, reauthorize and accept only a metadata-only change.
      def attachment_version!(id, receipt, witness)
        @staff.transaction do |_user, proof|
          row = Order.appointments.lock("FOR SHARE NOWAIT").find(id)
          person = Taker.live.lock("FOR SHARE NOWAIT").find(row.taker_id)
          raise Patients::Denied unless ::Appointments::InvitationAccess.verified?(proof, person)
          raise InvalidAppointmentResult unless stable_fields(row) == witness && appointment_integer?(row.lock_version, receipt[:version])
          row.lock_version
        end
      end

      def receipt!(row, step, value, body)
        Completion.verify_round!(row)
        data = row.fulfillment
        raise InvalidAppointmentResult unless row.order_no == @number && data["attempt_no"] == @attempt &&
          row.assignment["taker_user_id"] == @user.id && appointment_integer?(row.lock_version, body["version"] + 1) &&
          (step == :start ? value == :started : value == row.lock_version)
        valid = case step
        when :arrival
          row.status == "scheduled" && data["state"] == (body["missing"].empty? ? "confirmed" : "pending") &&
            data["missing"] == body["missing"] && data["submitted_at"].present?
        when :contact
          row.status == "scheduled" && data["state"] == "confirmed" && data.fetch("contacts").last.fetch("result") == body["result"]
        when :absence
          row.status == "scheduled" && data["state"] == "confirmed" && data.dig("absence", "state") == "reported"
        when :start
          row.status == "in_service" && data["state"] == "started" && data["started_at"].present? && !data["verification"]
        when :completion
          row.status == "pending_completion" && data["state"] == "submitted" && data["ended_at"].present? &&
            data["completion_submitted_at"].present?
        when :interrupt
          stop = data.fetch("termination")
          row.status == "pending_completion" && data["state"] == "interrupted" && data["ended_at"].present? &&
            stop.values_at("actor_type", "actor_id", "at", "reason") == [ "User", @user.id, data["ended_at"], body["reason"].strip ] &&
            Array(data["completion_blocks"]).include?("interruption") && !data["completion_due_at"] && !data["completion_submitted_at"] &&
            !row.completed_at && !row.details["overtime_offer"] && !Order.for_parents(row.id).exists?(status: "in_service")
        end
        raise InvalidAppointmentResult unless valid
        { number: @number, attempt_no: @attempt, version: row.lock_version, status: row.status, state: data["state"] }
      end
    end
  end
end
