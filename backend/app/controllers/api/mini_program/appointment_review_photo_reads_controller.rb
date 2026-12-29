module Api
  module MiniProgram
    class AppointmentReviewPhotoReadsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Reviews = ::Appointments::Reviews

      # Explicit single-image read. Never issue a reusable URL or an
      # attachment identifier, and never authorize from a cached review.
      def create
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        # Keep Rack from deriving a content fingerprint from this private response.
        response.headers["Last-Modified"] = Time.current.httpdate
        body = appointment_json!
        appointment_fields!(body, "review_version", "position")
        position = body["position"]
        raise InvalidAppointmentInput unless appointment_integer?(body["review_version"], 1) && appointment_integer?(position, 1)

        number = request.path_parameters[:number]
        raise Patients::Denied unless appointment_number?(number)
        id = Order.appointments.where(order_no: number, user_id: @user.id).pick(:id) || raise(Patients::Denied)
        session = buyer_session
        encoded = ::Appointments::ReviewOrigin.with_session(session, id, 1) do |row, buyer|
          raise Patients::Denied unless buyer.id == @user.id && row.order.user_id == buyer.id &&
            row.order.order_no == number && row.persisted? && row.direction == 1
          raise InvalidAppointmentResult unless row.order.lock_version == body["version"] && row.version == body["review_version"]
          file_id = current_photo!(row, position)
          result = Reviews.photo(session, id, direction: 1, version: row.version, attachment_id: file_id)
          image = verified_image!(result)
          entry = Reviews.audit!(row, buyer, "photo", position: position)
          raise InvalidAppointmentResult unless entry.is_a?(Log) && entry.persisted? && entry.status == "success" &&
            entry.source == "user" && entry.actor_type == "User" && entry.actor_id == buyer.id &&
            entry.target_type == "Order" && entry.target_id == id && entry.action == "appointment.review_photo"
          ActiveSupport::JSON.encode(body.merge("number" => number).merge(image))
        end
        raise InvalidAppointmentResult unless encoded.is_a?(String)
        render json: encoded
      rescue InvalidAppointmentInput
        render_error(:bad_request, "invalid_review_photo", "请核对原单、评价版本和图片位置")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidAppointmentResult, MediaUpload::Invalid, ActiveStorage::Error, ActiveRecord::RecordInvalid,
          ActiveRecord::RecordNotSaved, ActiveRecord::RecordNotUnique, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout,
          ActiveRecord::StaleObjectError, KeyError, ArgumentError, TypeError, JSON::GeneratorError
        render_error(:conflict, "review_photo_unavailable", "图片暂时无法核实，请刷新原单后重试")
      end

      private

      def current_photo!(row, position)
        control = row.control
        raise InvalidAppointmentResult unless control.is_a?(Hash) && (history = control["history"]).is_a?(Array) &&
          history.size == row.version && history.each_with_index.all? { |item, i| item.is_a?(Hash) && item["version"].eql?(i + 1) } && row.valid?
        photos, checks = row.current.values_at("photos", "checks")
        raise InvalidAppointmentResult unless photos.is_a?(Array) && checks.is_a?(Hash) && photos.all? { |p| p.is_a?(Hash) }
        ids = photos.pluck("id")
        raise InvalidAppointmentResult unless ids.uniq == ids && ids.all? { |id| appointment_integer?(id, 1) }
        photo = photos[position - 1] || raise(Patients::Denied)
        id = photo["id"]
        # A retained image can originate in an older edition. It must still be
        # present in this edition and in its own original submission.
        raise InvalidAppointmentResult unless photo["key"].is_a?(String) && photo["key"].match?(/\A[0-9a-f]{64}\z/) &&
          checks["photo:#{id}"].in?(%w[pending pass reject]) && history.any? { |item|
            item["key"] == photo["key"] && item["photos"].is_a?(Array) && item["photos"].include?(photo)
          }
        id
      end

      def verified_image!(result)
        raise InvalidAppointmentResult unless result.is_a?(Array) && result.size == 2
        type, bytes = result
        raise InvalidAppointmentResult unless MediaUpload::IMAGES.value?(type) && bytes.is_a?(String) &&
          bytes.bytesize.between?(1, MediaUpload::PURPOSES.fetch(:content_image).fetch(:limit)) &&
          Marcel::MimeType.for(StringIO.new(bytes)) == type
        { content_type: type, base64: Base64.strict_encode64(bytes) }
      end
    end
  end
end
