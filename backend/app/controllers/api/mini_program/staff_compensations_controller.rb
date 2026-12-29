module Api
  module MiniProgram
    class StaffCompensationsController < BaseController
      wrap_parameters false
      Claim = ::Appointments::Compensation
      Case = ::Appointments::CompensationCase
      PAGE = AccountPagination::PAGE_SIZE
      MAX = AccountPagination::MAX_SAFE_INTEGER

      class InvalidInput < StandardError; end
      class Unavailable < StandardError; end

      rescue_from InvalidInput do
        render_error(:bad_request, "invalid_compensation", "请核对原单和补偿申请内容")
      end
      rescue_from Patients::Denied, ActiveRecord::RecordNotFound do
        @app ? with_current_user { head :not_found } : head(:not_found)
      end
      rescue_from Unavailable, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked, ActiveRecord::StaleObjectError,
          ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, KeyError, TypeError, ArgumentError do
        render_error(:conflict, "compensation_unavailable", "请重新核对原单补偿进度")
      end
      rescue_from Catalog::Error, MediaUpload::Invalid do |error|
        render_error(:unprocessable_content, "invalid_compensation", error.message)
      end
      rescue_from MediaUpload::Failed do
        render_error(:service_unavailable, "upload_failed", "凭证未能保存，请先核对原单进度")
      end

      def index
        before_id = cursor!
        render json: with_staff { |scope, person|
          scope = scope.where("orders.id < ?", before_id) if before_id
          rows = scope.order(id: :desc).limit(PAGE + 1).to_a
          items = rows.first(PAGE).filter_map do |row|
            next unless row.id.between?(1, MAX)
            data = summary(row, person)
            data.slice(:number, :status, :cancelled_at).merge(id: row.id)
          rescue Patients::Denied
            # A cancelled invitation or a cancellation after a recorded start
            # is not an application. Never include it as an available order.
            nil
          end
          { items: items, next_before_id: (rows[PAGE - 1].id if rows.size > PAGE) }
        }
      end

      def show
        raise InvalidInput unless empty_read? && request.query_string.empty?
        render json: original
      end

      def create
        input = submission!
        # Compensation owns both authorization checks. Do not hold a database
        # transaction or person lock while converting and storing the photo.
        id = with_staff do |scope, person|
          row = scope.find_by!(order_no: number!)
          raise Patients::Denied unless row.cancellation["attempt_no"] == input[:attempt]
          summary(row, person)
          row.id
        end
        input[:photos] = [ normalize_upload(input.delete(:photo)) ]
        Claim.request!(staff_session, id, **input)
        # A retry may have found an earlier application or a completed review.
        # Read the original account's current outcome; never echo the upload.
        result = original
        raise Unavailable unless result[:attempt_no] == input[:attempt] && result[:status] != "available"
        render json: result
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :journey, :reason, :departed_at, :attempt_no, :role_version ])
        super
      end

      def empty_read? = request.raw_post.to_s.empty? && request.request_parameters.empty?

      def cursor!
        raise InvalidInput unless empty_read?
        return if request.query_string.empty?
        query = request.query_parameters
        cursor = Directory.id(query["before_id"])
        raise InvalidInput unless query.keys == [ "before_id" ] && !request.query_string.include?("&") && cursor&.between?(1, MAX)
        cursor
      end

      def number!
        value = request.path_parameters[:number]
        raise Patients::Denied unless value.is_a?(String) && BusinessNumber::FORMAT.match?(value)
        value
      end

      def staff_session
        @staff_session ||= MiniProgramRole::StaffSession.new(app: @app, token: session_token, role_version: role_version)
      end

      def with_staff
        staff_session.transaction do |actor, proof|
          person = Taker.live.where(user_id: actor.id, status: [ 1, 4 ]).lock("FOR SHARE NOWAIT")
            .select(:id, :user_id, :status, :deleted_at, :staff_epoch).take!
          raise Patients::Denied unless actor.id == @user.id && ::Appointments::InvitationAccess.verified?(proof, person)
          scope = Order.appointments.where(status: "cancelled")
            .where("details->'cancellation' @> ?::jsonb", { taker_user_id: actor.id }.to_json)
            .select(:id, :order_no, :status, :completed_at, :payment_status, :user_id, :taker_id, :details).lock("FOR UPDATE NOWAIT")
          yield scope, person
        end
      end

      def original
        with_staff do |scope, person|
          row = scope.find_by!(order_no: number!)
          summary(row, person)
        end
      end

      # The cancellation retains the accepted round after the live taker_id
      # is cleared. It never grants access to the former customer record.
      def summary(row, person)
        facts = row.cancellation
        attempt = facts["attempt_no"]
        raise Patients::Denied unless facts["taker_user_id"] == person.user_id && attempt.is_a?(String) &&
          BusinessNumber::FORMAT.match?(attempt) && BusinessNumber::FORMAT.match?(row.order_no)
        evidence = Case.new(row)
        evidence.verify!
        raise Unavailable unless row.fulfillment.is_a?(Hash)
        arrived = evidence.arrival&.dig("arrived_at")
        data = { number: row.order_no, attempt_no: attempt, accepted_at: stamp(row.assignment.fetch("accepted_at")),
          arrived_at: (stamp(arrived) if arrived), cancel_requested_at: stamp(facts.fetch("requested_at")),
          cancelled_at: stamp(facts.fetch("closed_at")) }
        if row.compensation
          raise Unavailable unless row.compensation.is_a?(Hash)
          progress = Claim.read(staff_session, row.id, attempt: attempt)
          data.merge(outcome(row, progress, evidence))
        else
          raise Patients::Denied unless facts["taker_id"] == person.id
          raise Unavailable if row.details.slice("compensation", "compensations").compact_blank.any? ||
            row.fulfillment["compensations"].present? || Fund.exists?(order_id: row.id, kind: Fund::COMPENSATION)
          data.merge(status: "available")
        end
      end

      def outcome(row, progress, evidence)
        claim = row.compensation
        raise Unavailable unless claim.is_a?(Hash) && row.fulfillment["compensations"].keys == [ @user.id.to_s ] &&
          claim.values_at("user_id", "taker_id", "attempt_no") == row.cancellation.values_at("taker_user_id", "taker_id", "attempt_no") &&
          progress.fetch("order_no") == row.order_no && Claim::STATES.key?(claim["status"]) &&
          progress["journey"].present? && progress["application_reason"].present?
        departed = Time.iso8601(claim.fetch("departed_at"))
        requested = Time.iso8601(claim.fetch("requested_at"))
        evidence.verify!(departed)
        raise Unavailable unless requested.between?(Time.iso8601(row.cancellation.fetch("closed_at")), Time.current)

        data = { status: claim["status"], departed_at: stamp(claim["departed_at"]), requested_at: stamp(claim["requested_at"]) }
        funds = Fund.where(order_id: row.id, kind: Fund::COMPENSATION)
        if claim["status"] == "approved"
          cents = claim["amount_cents"]
          raise Unavailable unless cents.is_a?(Integer) && cents.between?(1, MAX) &&
            funds.pluck(:id, :user_id, :amount, :frozen_change) == [ [ claim.fetch("fund_id"), @user.id, cents, 0 ] ]
          data[:amount_cents] = cents
        else
          raise Unavailable if claim.key?("amount_cents") || claim.key?("fund_id") || funds.exists?
        end
        if claim["status"] == "pending"
          raise Unavailable if claim.key?("reviewed_at") || claim.key?("reason") || claim.key?("reviewer_id")
        else
          reviewed = Time.iso8601(claim.fetch("reviewed_at"))
          raise Unavailable unless reviewed.between?(requested, Time.current) && progress["reason"].present?
          data[:reviewed_at] = stamp(claim["reviewed_at"])
          data[:reason] = ::Appointments::Change.note(progress["reason"]) if claim["status"] == "rejected"
        end
        data
      rescue Catalog::Error
        raise Unavailable
      end

      def stamp(value) = Time.iso8601(value).utc.iso8601(3)

      # A WeChat temporary filename may have no extension. Infer it only for
      # those temporary names. CompensationPhoto still validates and strips
      # the file and binds the encrypted image to the original round.
      def normalize_upload(photo)
        return photo unless [ "", ".tmp" ].include?(File.extname(photo.original_filename.to_s).downcase)
        return photo unless photo.size.between?(1, MediaUpload::PURPOSES.fetch(:content_image).fetch(:limit))

        extension = MediaUpload::IMAGES.key(Marcel::MimeType.for(photo.tempfile))
        photo.tempfile.rewind
        return photo unless extension
        photo.dup.tap { |file| file.original_filename = "proof.#{extension}" }
      end

      def submission!
        raise InvalidInput unless request.query_string.empty? && request.media_type == "multipart/form-data"
        body = request.request_parameters
        fields = %w[attempt_no departed_at journey photo reason]
        fields.unshift("_method") if body["_method"] == "POST"
        pairs = request.get_header("rack.request.form_pairs")
        raise InvalidInput unless body.keys.sort == fields && pairs.is_a?(Array) && pairs.map(&:first).sort == fields
        attempt, time, journey, reason, photo = body.values_at("attempt_no", "departed_at", "journey", "reason", "photo")
        raise InvalidInput unless attempt.is_a?(String) && BusinessNumber::FORMAT.match?(attempt) &&
          time.is_a?(String) && time.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z\z/) &&
          journey.is_a?(String) && reason.is_a?(String) && photo.is_a?(ActionDispatch::Http::UploadedFile)
        departure = Time.iso8601(time)
        raise InvalidInput unless departure.utc.iso8601(3) == time

        { attempt: attempt, departed_at: departure, journey: journey, reason: reason, photo: photo }
      rescue ArgumentError
        raise InvalidInput
      end
    end
  end
end
