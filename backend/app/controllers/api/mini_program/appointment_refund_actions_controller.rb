module Api
  module MiniProgram
    class AppointmentRefundActionsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Service = ::Appointments::ServiceRefund
      Overtime = ::Appointments::OvertimeRefund
      BALANCE = %w[paid_cents refunded_cents reserved_cents ceiling_cents].freeze
      APPLICATION = %w[version requested_cents amount_cents suggested_cents].freeze
      RECEIPT = %w[refund_no requested_at status requested_cents].freeze

      def preview = refund_action(preview: true)
      def create = refund_action(preview: false)

      private

      def refund_action(preview:)
        with_appointment_request(invalid: "invalid_refund_request", unavailable: "refund_unavailable") do |session, originals, body, number|
          segment = request.path_parameters[:segment_number]
          raise Patients::Denied if segment && !appointment_number?(segment)
          note = validate_refund!(body, preview)
          Order.transaction(requires_new: true) do
            # Resolve only identifiers before the service locks the bindings,
            # buyer, original booking and, for overtime, its payment rows.
            parent = originals.select(:id, :app_id, :patient_id, :service_id, :area_id, :hospital_id).take!
            scope = segment ? supplements(parent, segment) : originals
            id = segment ? scope.pick(:id) : parent.id
            raise Patients::Denied unless id
            options = segment ? { segment: id } : {}
            flow = segment ? Overtime : Service
            quote = flow.preview(session, parent.id, **options, requested_cents: body["requested_cents"])
            order = scope.find(id)
            raise Patients::Denied if segment && !originals.exists?(parent.attributes)

            data = estimate!(flow, order, body, quote)
            confirmation = ::Appointments::Checkout.fingerprint(
              [ @app.id, @user.id, @identity.id, flow.name, number, segment, order.payment_no, order.payment["transaction_no"],
                body["version"], body["requested_cents"], data["amount_cents"], quote["ticket"] ].to_json)
            if preview
              result = data.merge(confirmation: confirmation)
            else
              raise InvalidAppointmentResult unless ActiveSupport::SecurityUtils.secure_compare(confirmation, body["confirmation"])
              receipt = flow.request!(session, parent.id, **options, ticket: quote["ticket"], reason: note)
              raise Patients::Denied if segment && !originals.exists?(parent.attributes)
              result = receipt!(flow, order, scope.find(id), data, receipt, note)
            end
            ActiveSupport::JSON.encode(result.merge(number: number, segment_number: segment))
          end
        end
      end

      def validate_refund!(body, preview)
        cents = body["requested_cents"]
        raise InvalidAppointmentInput unless cents.nil? || appointment_integer?(cents, 1)
        if preview
          appointment_fields!(body, "requested_cents")
        else
          appointment_fields!(body, "requested_cents", "confirmation", "reason")
          raise InvalidAppointmentInput unless body["confirmation"].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(body["confirmation"]) &&
            body["reason"].is_a?(String) && body["reason"].present?
          ::Appointments::Change.note(body["reason"])
        end
      end

      def supplements(parent, segment)
        Order.for_parents(parent.id).where(user_id: @user.id, order_no: segment)
          .where(parent.attributes.except("id"))
          .where("jsonb_typeof(details->'parent_order_id') = 'number'")
          .where("checkout->>'choice' = 'overtime' AND jsonb_typeof(checkout->'parent_id') = 'number' AND checkout->>'parent_id' = ?", parent.id.to_s)
      end

      def estimate!(flow, order, body, quote)
        raise InvalidAppointmentResult unless quote.is_a?(Hash) && quote["ticket"].is_a?(String) && quote["ticket"].present? &&
          flow::BASIS.key?(quote["basis"]) && quote["version"].eql?(body["version"]) && order.lock_version == body["version"] &&
          quote["requested_cents"].eql?(body["requested_cents"]) && BALANCE.all? { |key| appointment_integer?(quote[key]) } &&
          quote["paid_cents"] == order.paid && quote["refunded_cents"] == order.refunded

        ceiling, amount, suggestion = quote.values_at("ceiling_cents", "amount_cents", "suggested_cents")
        # An unused segment holds its whole remainder. The suggested amount
        # for a partially used segment can be lower than the reservation.
        requested = body["requested_cents"]
        expected = requested && quote["basis"] != "unused" ? [ requested, ceiling ].min : ceiling
        raise InvalidAppointmentResult unless ceiling == order.paid - order.refunded - quote["reserved_cents"] &&
          appointment_integer?(amount, 1) && amount == expected &&
          (suggestion.nil? || (appointment_integer?(suggestion, 1) && suggestion <= ceiling))

        # Keep the GET estimate's public fields, including explicit nulls.
        quote.slice(*BALANCE, "basis", "version", "amount_cents").merge("requested_cents" => requested, "suggested_cents" => suggestion)
      end

      def receipt!(flow, before, order, data, receipt, note)
        # A segment request can advance both versions. Check and return the
        # version of the payment carrying the new reservation only.
        prior = before.refund_items
        items = order.refund_items
        raise InvalidAppointmentResult unless receipt.is_a?(Hash) && items.is_a?(Array) && items.size == prior.size + 1 &&
          items.take(prior.size).eql?(prior) && order.refund_status == "processing" &&
          appointment_integer?(order.lock_version, before.lock_version + 1) && order.payment_no == before.payment_no &&
          order.payment == before.payment && order.payment_status == "paid" && order.paid == before.paid && order.refunded == before.refunded

        item = items.last
        raise InvalidAppointmentResult unless item.is_a?(Hash) && item["requested_at"].is_a?(String) &&
          item["refund_no"].is_a?(String) && Payments::NUMBER.match?(item["refund_no"]) && prior.none? { |r| r["refund_no"] == item["refund_no"] } &&
          receipt.values_at(*RECEIPT).eql?(item.values_at(*RECEIPT))
        verify_application!(flow, order, item, data, note)

        { version: order.lock_version, requested_cents: item["requested_cents"], amount_cents: item["amount_cents"],
          status: "requested", requested_at: appointment_time!(Time.iso8601(item["requested_at"])) }
      end

      def verify_application!(flow, order, item, data, note)
        kind = flow == Overtime ? "overtime" : "service"
        raise InvalidAppointmentResult unless item["kind"] == kind && item["status"] == "requested" && item["decision"] == "manual" &&
          item.values_at("approval", "attempted", "refunded_at", "reviewed_at").all?(&:nil?) &&
          item["payment_no"] == order.payment_no && item["transaction_no"] == order.payment["transaction_no"] &&
          item["applicant_id"].eql?(@user.id) && item["identity_id"].eql?(@identity.id) && flow.reason_for(order, item) == note &&
          item.values_at(*APPLICATION).eql?(data.values_at(*APPLICATION))

        cash = item.dig("suggestion", "basis", "cash")
        raise InvalidAppointmentResult unless cash.is_a?(Hash) && cash.slice(*BALANCE).eql?(data.slice(*BALANCE)) && cash["reason"] == data["basis"]
      end
    end
  end
end
