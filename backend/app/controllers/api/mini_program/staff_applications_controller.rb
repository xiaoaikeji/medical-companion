module Api
  module MiniProgram
    class StaffApplicationsController < BaseController
      wrap_parameters false
      Application = ::MiniProgramStaffApplication
      class InvalidInput < StandardError; end

      rescue_from InvalidInput, JSON::ParserError do
        render_error(:bad_request, "invalid_application", "请核对申请内容")
      end
      rescue_from Application::Changed, ActiveRecord::RecordNotUnique, ActiveRecord::StaleObjectError,
          ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked do
        render_error(:conflict, "application_changed", "申请或材料要求已变化，请重读本人申请")
      end
      rescue_from Application::Invalid, ActiveRecord::RecordInvalid, MediaUpload::Invalid do
        render_error(:unprocessable_content, "invalid_application", "请核对申请资料、服务范围和材料要求")
      end
      rescue_from MediaUpload::Failed do
        render_error(:service_unavailable, "proof_unavailable", "证明未能保存，请先核对申请进度")
      end

      def show
        raise InvalidInput unless request.query_string.empty? && request.request_parameters.empty? && request.raw_post.to_s.empty?
        render json: locked { |application| application.progress }
      end

      def options
        raise InvalidInput unless request.query_string.empty? && request.raw_post.to_s.empty?
        render json: locked(type: MiniProgramOnboarding, &:options)
      end

      def agreement
        query = request.query_string
        raise InvalidInput unless request.raw_post.to_s.empty? && (query.empty? || query.match?(/\Arevision=[0-9a-f]{64}\z/))
        render json: locked(type: MiniProgramOnboarding) { |form| form.agreement(query.presence&.delete_prefix("revision=")) }
      end

      def create
        blobs = []
        photos = request.media_type == "multipart/form-data" ? uploaded_proofs : []
        input = parse_input(photos.presence)
        if photos.any?
          id, proofs = locked(type: MiniProgramOnboarding) { |form| form.prepare_application(input, photos) }
          proofs.each { |proof| blobs << proof.create_blob! }
        end
        receipt = locked(type: MiniProgramOnboarding) { |form| form.apply!(input, id, blobs) }
        render json: receipt, status: :created
      ensure
        blobs.each { |blob| blob.purge unless blob.attachments.exists? }
      end

      def resubmit
        input = parse_input
        render json: locked(refresh: true) { |application| application.resubmit!(input) }
      end

      def skill
        photo = request.media_type == "multipart/form-data" ? uploaded_photo : nil
        input = parse_input(photo)
        if photo
          proof = locked { |application| application.prepare(input, normalize(photo)) }
          blob = proof.create_blob!
        end
        # Reauthenticate after image processing and check the same revision,
        # eligibility and requirements inside the final write transaction.
        render json: locked(refresh: true) { |application| application.submit_skill!(input, blob) }
      ensure
        blob.purge if blob && !blob.attachments.exists?
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :revision, :expires_at, :area_id, :skill_id ])
        super
      end

      def locked(refresh: false, type: Application)
        @original ||= [ @identity.id, @user.id ]
        ApplicationRecord.uncached do
          with_current_user do
            raise Application::Changed unless @original == [ @identity.id, @user.id ]
            build = -> { type.new(@user, @identity, session_token, request.headers["X-Role-Version"]) }
            ApplicationRecord.transaction(requires_new: true) do
              value = yield build.call
              refresh ? build.call.progress : value
            end
          end
        end
      end

      def parse_input(photo = nil)
        raise InvalidInput unless request.query_string.empty? && (photo || request.media_type == "application/json")
        raw = photo ? request.request_parameters["payload"] : request.raw_post
        raise InvalidInput unless raw.is_a?(String)
        data = JSON.parse(raw, allow_duplicate_key: false)
        raise InvalidInput unless data.is_a?(Hash) && data["revision"].is_a?(String) && data["revision"].match?(/\A[0-9a-f]{64}\z/)
        data
      end

      def uploaded_proofs
        body = request.request_parameters
        pairs = request.get_header("rack.request.form_pairs")
        photos = body["photos"]
        raise InvalidInput unless body.keys.sort == %w[payload photos] && photos.is_a?(Array) && photos.any? &&
          pairs.is_a?(Array) && pairs.map(&:first).sort == [ "payload", *Array.new(photos.size, "photos[]") ] &&
          photos.all? { |file| file.is_a?(ActionDispatch::Http::UploadedFile) }
        raise Application::Invalid if photos.sum(&:size) > TakerProof::PURPOSE[:limit]
        photos.map { |file| normalize(file) }
      end

      def uploaded_photo
        body = request.request_parameters
        pairs = request.get_header("rack.request.form_pairs")
        fields = %w[payload photo]
        raise InvalidInput unless body.keys.sort == fields && pairs.is_a?(Array) && pairs.map(&:first).sort == fields &&
          body["photo"].is_a?(ActionDispatch::Http::UploadedFile)
        body["photo"]
      end

      def normalize(photo)
        return photo unless [ "", ".tmp" ].include?(File.extname(photo.original_filename.to_s).downcase)
        return photo unless photo.size.between?(1, TakerProof::PURPOSE[:limit])
        extension = MediaUpload::IMAGES.key(Marcel::MimeType.for(photo.tempfile))
        photo.tempfile.rewind
        return photo unless extension
        photo.dup.tap { |file| file.original_filename = "proof.#{extension}" }
      end
    end
  end
end
