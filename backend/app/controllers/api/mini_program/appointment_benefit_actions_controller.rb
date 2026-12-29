module Api
  module MiniProgram
    class AppointmentBenefitActionsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Benefits = ::Appointments::BenefitRequest
      Passes = ::Appointments::PassReturn

      def preview_benefits = benefit_action(Benefits, preview: true)
      def request_benefits = benefit_action(Benefits, preview: false)
      def preview_pass = benefit_action(Passes, preview: true)
      def request_pass = benefit_action(Passes, preview: false)

      private

      def benefit_action(flow, preview:)
        submit_appointment(invalid: "invalid_benefit_request", unavailable: "benefit_unavailable") do |session, id, body|
          if preview
            appointment_fields!(body)
          else
            appointment_fields!(body, "confirmation", "reason")
            raise InvalidAppointmentInput unless body["confirmation"].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(body["confirmation"]) &&
              body["reason"].is_a?(String) && body["reason"].present?
            note = ::Appointments::Change.note(body["reason"])
          end

          # The service acquires origin and current bindings before buyer and
          # order. The outer transaction keeps those locks through submission.
          quote = flow.preview(session, id)
          order = Order.appointments.where(user_id: @user.id).find(id)
          raise InvalidAppointmentResult unless order.lock_version == body["version"] && quote.is_a?(Hash) &&
            quote["ticket"].is_a?(String) && quote["ticket"].present?
          data = flow == Benefits ? benefit_preview!(quote) : pass_preview!(quote)
          confirmation = ::Appointments::Checkout.fingerprint(
            [ @app.id, @user.id, flow.action, order.order_no, order.lock_version, quote["ticket"] ].to_json)
          next data.merge(version: order.lock_version, confirmation: confirmation) if preview

          raise InvalidAppointmentResult unless ActiveSupport::SecurityUtils.secure_compare(confirmation, body["confirmation"])
          previous = applications!(order, flow)
          receipt = flow.request!(session, id, ticket: quote["ticket"], reason: note)
          receipt!(flow, order.reload, body["version"], previous, receipt, note)
        end
      end

      def benefit_preview!(quote)
        points, coupon = quote.values_at("points", "coupon")
        raise InvalidAppointmentResult unless points.nil? || appointment_integer?(points)
        unless coupon.nil?
          raise InvalidAppointmentResult unless coupon.is_a?(Hash) && label?(coupon["name"]) &&
            boolean?(coupon["expired"]) && boolean?(coupon["handled"])
          coupon = coupon.slice("name", "expired", "handled")
        end
        raise InvalidAppointmentResult unless points.to_i.positive? || (coupon && !coupon["handled"])
        { points: points, coupon: coupon }
      end

      def pass_preview!(quote)
        name, group, remaining, units, expired = quote.values_at("name", "group", "remaining", "units", "expired")
        raise InvalidAppointmentResult unless label?(name) && label?(group) && appointment_integer?(remaining) &&
          appointment_integer?(units, 1) && remaining < units && boolean?(expired)
        { name: name, group: group, remaining: remaining, units: units, expired: expired }
      end

      def label?(value) = value.is_a?(String) && value.present?
      def boolean?(value) = value == true || value == false

      def applications!(order, flow)
        rows = order.details.dig(flow.key, "items") || []
        raise InvalidAppointmentResult unless rows.is_a?(Array) && rows.all? { |item| item.is_a?(Hash) }
        rows
      end

      def receipt!(flow, order, version, previous, receipt, note)
        items = applications!(order, flow)
        item = items.last
        raise InvalidAppointmentResult unless receipt.is_a?(Hash) && order.lock_version > version && items.size == previous.size + 1 &&
          items.take(previous.size) == previous && item["version"].eql?(version) && item["order_no"] == order.order_no &&
          item["applicant_id"] == @user.id && item["identity_id"] == @identity.id && flow.note(order, item) == note &&
          item["status"] == "requested" && order.details.dig(flow.key, "state") == "requested" &&
          item["number"].is_a?(String) && flow::NUMBER.match?(item["number"]) && item["number"].start_with?("#{flow.prefix}#{order.id}X") &&
          previous.none? { |prior| prior["number"] == item["number"] } && item["requested_at"].is_a?(String) &&
          receipt.values_at("number", "status", "requested_at") == item.values_at("number", "status", "requested_at")
        { version: order.lock_version, status: "requested", requested_at: appointment_time!(Time.iso8601(item["requested_at"])) }
      end
    end
  end
end
