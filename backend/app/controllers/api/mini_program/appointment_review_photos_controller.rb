module Api
  module MiniProgram
    class AppointmentReviewPhotosController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Flow = ::Appointments::ReviewPhotoSubmission

      def create
        perform(:buyer)
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :payload, :photos ])
        super
      end

      def perform(kind)
        number = request.path_parameters[:number]
        raise Patients::Denied unless appointment_number?(number)
        body, files = block_given? ? yield : submission!(kind)
        flow = Flow.new(app: @app, token: session_token, role_version: role_version, kind: kind,
          number: number, body: body, files: files)
        render json: block_given? ? flow.correction : flow.submit!
      rescue JSON::ParserError, InvalidAppointmentInput
        render_error(:bad_request, "invalid_review_photos", "请核对原单、评价版本和图片位置")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue MediaUpload::Invalid
        render_error(:unprocessable_content, "invalid_review_image", "请使用有效图片，合计不超过 10 MB，超限请压缩后重试")
      rescue Flow::Changed, Catalog::Error, ActiveRecord::StaleObjectError, ActiveRecord::Deadlocked,
          ActiveRecord::LockWaitTimeout, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved,
          ActiveRecord::RecordNotUnique, KeyError, TypeError, ArgumentError, JSON::GeneratorError
        render_error(:conflict, "review_photos_changed", "评价或服务记录有变化，请刷新原单后核对")
      rescue MediaUpload::Failed, ActiveStorage::Error
        render_error(:service_unavailable, "review_upload_failed", "图片暂时无法保存，请先核对原单")
      end

      def submission!(kind)
        body, files = request.media_type == "multipart/form-data" ? multipart! : [ appointment_json!, [] ]
        raise InvalidAppointmentInput unless appointment_integer?(body["review_version"]) &&
          body["upload_count"].eql?(files.size) && (kind == :buyer || appointment_number?(body["attempt_no"]))
        if kind == :appeal
          appointment_fields!(body, "attempt_no", "upload_count", "review_id", "review_version", "reason")
          raise InvalidAppointmentInput unless files.any? && appointment_integer?(body["review_id"], 1) &&
            body["review_version"].positive? && body["reason"].is_a?(String) && body["reason"].present?
        else
          review_fields!(body, kind)
        end
        [ body, files ]
      end

      def review_fields!(body, kind)
        keys = %w[review_version key rating photo_count keep upload_count]
        keys << "attempt_no" if kind == :staff
        keys << "content" if body.key?("content")
        appointment_fields!(body, *keys)
        count, keep = body.values_at("photo_count", "keep")
        raise InvalidAppointmentInput unless appointment_integer?(count) && (count.positive? || body["upload_count"].positive?) &&
          keep.is_a?(Array) && keep.all? { |i| appointment_integer?(i, 1) && i <= count } &&
          keep.each_cons(2).all? { |a, b| a < b } && body["key"].is_a?(String) && body["key"].match?(/\A[\w-]{1,64}\z/) &&
          body["rating"].is_a?(Integer) && body["rating"].between?(1, 5) && (!body.key?("content") || body["content"].is_a?(String))
      end

      def multipart!
        raise InvalidAppointmentInput unless request.query_string.empty?
        fields = request.request_parameters
        names = request.request_parameters_list&.map(&:first)
        files = fields["photos"]
        raise InvalidAppointmentInput unless names && names.count("payload") == 1 && (names - %w[payload photos[]]).empty? &&
          fields["payload"].is_a?(String) && files.is_a?(Array) && files.any? && files.size == names.size - 1 &&
          files.all? { |file| file.is_a?(ActionDispatch::Http::UploadedFile) }
        body = JSON.parse(fields["payload"], allow_duplicate_key: false)
        raise InvalidAppointmentInput unless body.is_a?(Hash) && appointment_integer?(body["version"])
        [ body, files ]
      end
    end
  end
end
