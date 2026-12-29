module Api
  module MiniProgram
    class AppointmentEstimatesController < BaseController
      wrap_parameters false

      class InvalidQuery < StandardError; end
      class InvalidEstimate < StandardError; end

      def show
        cents = requested_cents
        number, segment = request.path_parameters.values_at(:number, :segment_number)
        return head :not_found unless business_number?(number) && (segment.nil? || business_number?(segment))

        data = Order.uncached { Order.transaction { preview(number, segment, cents) } }
        render json: { number: number, segment_number: segment }.merge(data)
      rescue InvalidQuery
        render_error(:bad_request, "invalid_query", "退款试算参数无效")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidEstimate, Catalog::Error, Payments::DeliveryError, KeyError, TypeError, ArgumentError
        render_error(:conflict, "estimate_unavailable", "暂时无法试算，请核对原单")
      end

      private

      def business_number?(value)
        value.is_a?(String) && BusinessNumber::FORMAT.match?(value)
      end

      def requested_cents
        raise InvalidQuery if !request.raw_post.to_s.empty? || request.request_parameters.any?
        query = request.query_parameters
        return if request.query_string.empty? && query.empty?

        # Rails keeps the last value for a repeated scalar. Reject any second
        # field before accepting the decoded value.
        value = query["requested_cents"]
        raise InvalidQuery if request.query_string.include?("&") || query.keys != [ "requested_cents" ] ||
          !value.is_a?(String) || !/\A[1-9]\d{0,15}\z/.match?(value) || value.to_i > AccountPagination::MAX_SAFE_INTEGER
        value.to_i
      end

      def preview(number, segment, cents)
        originals = Order.appointments.where(user_id: @user.id, order_no: number)
        parent = originals.select(:id, :app_id, :patient_id, :service_id, :area_id, :hospital_id).take!
        session = Patients::Session.new(app: @app, token: session_token)

        # The previews re-authorize the binding and buyer and lock the payment.
        # Keep those locks until the public numbers have been checked again.
        if segment
          rows = Order.for_parents(parent.id).where(user_id: @user.id, order_no: segment)
            .where(parent.attributes.except("id"))
            .where("jsonb_typeof(details->'parent_order_id') = 'number'")
            .where("checkout->>'choice' = 'overtime' AND jsonb_typeof(checkout->'parent_id') = 'number' AND checkout->>'parent_id' = ?", parent.id.to_s)
          id = rows.pick(:id) || raise(Patients::Denied)
          quote = ::Appointments::OvertimeRefund.preview(session, parent.id, segment: id, requested_cents: cents)
          raise Patients::Denied unless rows.exists?(id)
        else
          quote = ::Appointments::ServiceRefund.preview(session, parent.id, requested_cents: cents)
        end
        raise Patients::Denied unless originals.exists?(parent.id)
        project(quote, segment, cents)
      end

      def project(quote, segment, cents)
        bases = segment ? ::Appointments::OvertimeRefund::BASIS : ::Appointments::ServiceRefund::BASIS
        raise InvalidEstimate unless bases.key?(quote["basis"]) && quote["requested_cents"] == cents

        fields = %w[version paid_cents refunded_cents reserved_cents ceiling_cents amount_cents]
        fields << "suggested_cents" unless quote["suggested_cents"].nil?
        valid = fields.all? do |key|
          quote[key].is_a?(Integer) && quote[key].between?(0, AccountPagination::MAX_SAFE_INTEGER)
        end

        raise InvalidEstimate unless valid

        # Preview tickets can submit applications. Never serialize the quote.
        quote.slice(*fields).merge("requested_cents" => cents, "suggested_cents" => quote["suggested_cents"], "basis" => quote["basis"])
      end
    end
  end
end
