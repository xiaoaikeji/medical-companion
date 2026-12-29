module Api
  module MiniProgram
    class StaffMaintenanceController < BaseController
      wrap_parameters false

      Flow = MiniProgramRole::Maintenance
      class InvalidInput < StandardError; end

      rescue_from InvalidInput, JSON::ParserError do
        render_error(:bad_request, "invalid_staff_maintenance", "请核对本人资料和提交内容")
      end
      rescue_from Patients::Denied, ActiveRecord::RecordNotFound do
        with_current_user { head :not_found }
      end
      rescue_from Flow::Changed, ActiveRecord::StaleObjectError, ActiveRecord::RecordInvalid,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::RecordNotUnique, Catalog::Error do
        render_error(:conflict, "staff_maintenance_changed", "资料或办理条件已变化，请刷新后核对")
      end
      rescue_from Flow::Invalid, MediaUpload::Invalid do
        render_error(:unprocessable_content, "invalid_staff_proof", "请核对证明、到期时间和生效情况")
      end
      rescue_from MediaUpload::Failed do
        render_error(:service_unavailable, "staff_proof_unavailable", "材料未能保存，请先核对办理进度")
      end

      def show
        check_read!
        raise InvalidInput unless request.query_string.empty?
        render json: locked(&:profile)
      end

      def skill
        multipart = request.media_type == "multipart/form-data"
        file = uploaded_photo if multipart
        body = input(file)
        raise InvalidInput unless integer?(body["skill_id"]) &&
          (body.keys - %w[revision skill_id expires_at effective]).empty?
        if file
          image = locked { |flow| flow.prepare(body, normalize(file)) }
          blob = image.create_blob!
        end
        render json: locked(writing: true) { |flow| flow.submit!(body, blob) }
      ensure
        blob.purge if blob && !blob.attachments.exists?
      end

      def projects
        check_read!
        unless request.query_string.empty?
          query = request.query_parameters
          before = Directory.id(query["before_id"]) if query["before_id"].is_a?(String)
          raise InvalidInput unless query.keys == [ "before_id" ] && !request.query_string.include?("&") && integer?(before)
        end
        render json: locked { |flow| flow.projects(before) }
      end

      def preference
        id = Directory.id(request.path_parameters[:id])
        body = input
        unless integer?(id) && body.keys.sort == %w[accepting revision] && [ true, false ].include?(body["accepting"])
          raise InvalidInput
        end
        render json: locked(writing: true) { |flow| flow.set_preference!(id, body["accepting"], body["revision"]) }
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :revision, :photo, :payload, :expires_at ])
        super
      end

      def locked(writing: false)
        session = MiniProgramRole::StaffSession.new(app: @app, token: session_token, role_version: role_version)
        result = Flow.access(session, @user.id, role_version, writing: writing) do |flow|
          value = yield flow
          value.is_a?(TakerProof) ? value : ActiveSupport::JSON.encode(value)
        end
        result || raise(Flow::Changed)
      end

      def integer?(value) = value.is_a?(Integer) && value.between?(1, AccountPagination::MAX_SAFE_INTEGER)

      def check_read!
        raise InvalidInput unless request.raw_post.to_s.empty? && request.request_parameters.empty?
      end

      def input(file = nil)
        raise InvalidInput unless request.query_string.empty? && (file || request.media_type == "application/json")
        raw = file ? request.request_parameters["payload"] : request.raw_post
        raise InvalidInput unless raw.is_a?(String)
        body = JSON.parse(raw, allow_duplicate_key: false)
        raise InvalidInput unless body.is_a?(Hash) && body["revision"].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(body["revision"])
        body
      end

      def uploaded_photo
        fields = request.request_parameters
        names = request.request_parameters_list&.map(&:first)
        raise InvalidInput unless names&.sort == %w[payload photo] && fields.keys.sort == %w[payload photo] &&
          fields["photo"].is_a?(ActionDispatch::Http::UploadedFile)
        fields["photo"]
      end

      # WeChat may supply a temporary filename. TakerProof still validates
      # the detected bytes, declared type, size and decoded image.
      def normalize(file)
        return file unless [ "", ".tmp" ].include?(File.extname(file.original_filename.to_s).downcase)
        return file unless file.size.between?(1, TakerProof::PURPOSE[:limit])
        extension = MediaUpload::IMAGES.key(Marcel::MimeType.for(file.tempfile))
        file.tempfile.rewind
        extension ? file.dup.tap { |copy| copy.original_filename = "proof.#{extension}" } : file
      end
    end
  end
end
