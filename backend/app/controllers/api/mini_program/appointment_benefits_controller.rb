module Api
  module MiniProgram
    class AppointmentBenefitsController < BaseController
      wrap_parameters false

      class InvalidHistory < StandardError; end

      def benefit_requests
        render_history(::Appointments::BenefitRequest) { |entry| benefit_result(entry) }
      end

      def pass_returns
        render_history(::Appointments::PassReturn) do |entry|
          name, group = entry.values_at("name", "group")
          raise InvalidHistory unless [ name, group ].all? { |label| label.is_a?(String) && label.present? }
          { name: name, group: group }
        end
      end

      private

      def render_history(flow)
        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "权益记录查询参数无效")
        end
        number = request.path_parameters[:number]
        return head :not_found unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)

        # Only resolve the public number here. Both histories authenticate the
        # owner again under the ordered binding, buyer and original order locks.
        id = Order.appointments.where(user_id: @user.id, order_no: number).pick(:id) || raise(Patients::Denied)
        session = Patients::Session.new(app: @app, token: session_token)
        seen = Set.new
        items = flow.history(session, id).map do |entry|
          # BR/PR numbers include the internal order id. Never expose them.
          key, state = entry.values_at("number", "status")
          raise InvalidHistory unless key.is_a?(String) && flow::NUMBER.match?(key) && key.start_with?("#{flow.prefix}#{id}X") && seen.add?(key)
          raise InvalidHistory unless flow::STATES.key?(state)
          reviewed = entry["reviewed_at"]
          raise InvalidHistory unless reviewed.nil? == (state == "requested")

          { requested_at: timestamp(entry["requested_at"]), reviewed_at: reviewed.nil? ? nil : timestamp(reviewed),
            status: state }.merge(yield(entry))
        end
        render json: { number: number, items: items }
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidHistory, Catalog::Error, Payments::DeliveryError, TypeError, KeyError
        render_error(:conflict, "benefit_mismatch", "权益记录待核实，请稍后重试")
      end

      def timestamp(value)
        raise InvalidHistory unless value.is_a?(String)
        Time.iso8601(value).utc.iso8601(3)
      rescue ArgumentError
        raise InvalidHistory
      end

      def benefit_result(entry)
        credited, coupon = entry.values_at("credited", "coupon")
        raise InvalidHistory unless credited.nil? || (credited.is_a?(Integer) && credited.between?(0, AccountPagination::MAX_SAFE_INTEGER))
        raise InvalidHistory unless coupon.nil? || coupon.in?(%w[return reissue])
        applied = !credited.nil? || !coupon.nil?
        raise InvalidHistory if applied && entry["status"].in?(%w[requested rejected])
        raise InvalidHistory if !applied && entry["status"] == "succeeded"

        { credited: credited, coupon: coupon }
      end
    end
  end
end
