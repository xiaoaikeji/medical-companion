module Api
  module MiniProgram
    class StaffReviewPhotosController < AppointmentReviewPhotosController
      def show
        perform(:staff) do
          query = request.query_parameters
          raise InvalidAppointmentInput unless request.raw_post.to_s.empty? && request.request_parameters.empty? &&
            !request.query_string.include?("&") && query.keys == [ "attempt_no" ] && appointment_number?(query["attempt_no"])
          [ query, [] ]
        end
      end

      def create
        perform(:staff)
      end

      def appeal
        perform(:appeal)
      end
    end
  end
end
