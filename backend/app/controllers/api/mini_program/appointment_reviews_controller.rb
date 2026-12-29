module Api
  module MiniProgram
    class AppointmentReviewsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      def create
        submit_appointment(invalid: "invalid_review", unavailable: "review_unavailable") do |session, id, body|
          check_input!(body)
          digest = ::Appointments::Checkout.fingerprint(body["key"])
          # Keep the service's buyer, order and direction locks until the
          # receipt has been compared with the stored review.
          expected = ::Appointments::ReviewOrigin.with_session(session, id, 1) do |row|
            expected_version!(row, body, digest)
          end
          result = ::Appointments::Reviews.submit!(session, id, direction: 1, version: body["review_version"],
            key: body["key"], rating: body["rating"], content: body["content"])
          review_receipt!(id, body, digest, expected, result)
        end
      end

      private

      def check_input!(body)
        fields = %w[review_version key rating]
        fields << "content" if body.key?("content")
        appointment_fields!(body, *fields)
        raise InvalidAppointmentInput unless appointment_integer?(body["review_version"]) &&
          body["key"].is_a?(String) && /\A[\w-]{1,64}\z/.match?(body["key"]) &&
          body["rating"].is_a?(Integer) && body["rating"].between?(1, 5) &&
          (!body.key?("content") || body["content"].is_a?(String))
      end

      # The original service replays any historic key. Only the current
      # text-only revision is a valid retry of this endpoint.
      def expected_version!(row, body, digest)
        history = review_history!(row)
        if history.last&.fetch("key") == digest
          raise InvalidAppointmentResult unless body["version"] <= row.order.lock_version &&
            body["review_version"] == row.version - 1
          return row.version
        end
        raise InvalidAppointmentResult unless body["version"] == row.order.lock_version &&
          body["review_version"] == history.size && history.none? { |entry| entry["key"] == digest }
        history.size + 1
      end

      def review_history!(row)
        control = row.control
        return [] if row.new_record? && control.nil?

        # Never submit an empty keep list for a review that has photos.
        raise InvalidAppointmentResult unless row.persisted? && control.is_a?(Hash) &&
          (history = control["history"]).is_a?(Array) && history.size == row.version &&
          history.each_with_index.all? { |entry, i| entry.is_a?(Hash) && entry["version"].eql?(i + 1) && entry["key"].is_a?(String) } &&
          history.pluck("key").uniq.size == history.size &&
          row.current["photos"] == [] && row.current["checks"].is_a?(Hash) &&
          control["edits"].is_a?(Integer) && control["edits"].between?(0, 1) && row.valid?
        history
      end

      def review_receipt!(id, body, digest, expected, result)
        row = Review.includes(:order).find_by!(order_id: id, direction: 1)
        history = review_history!(row)
        text = body["content"]&.strip.presence
        raise InvalidAppointmentResult unless row.order.user_id == @user.id && row.version == expected &&
          history.last["key"] == digest && row.rating == body["rating"] && row.read(row.content, "text") == text &&
          result.is_a?(Hash) && result.values_at(:id, :version, :rating, :status, :edits, :content, :photos)
            .eql?([ row.id, row.version, row.rating, row.label, row.control["edits"], text, [] ])

        { version: row.order.lock_version, review_version: row.version, rating: row.rating, status: row.label, edits: row.control["edits"] }
      end
    end
  end
end
