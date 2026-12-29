module Api
  module MiniProgram
    class AppointmentCoordinatedCheckoutsController < BaseController
      include AppointmentCheckoutFields
      wrap_parameters false

      Checkout = ::Appointments::Checkout
      UNAVAILABLE = "coordination_checkout_unavailable"

      def options
        submit_checkout do |body|
          appointment_fields!(body)
          choices = @flow.options(@id, version: @version)
          order = agreed_order!
          checkout_options!(choices, at: start(order), **context(order)).merge(version: @version)
        end
      end

      def preview
        submit_checkout do |body|
          appointment_fields!(body, "selection")
          selection = checkout_selection!(body.fetch("selection"))
          order, quote, price = quote!(selection)
          { version: @version, selection: selection, quote: price, confirmation: digest(order, selection, quote.ticket) }
        end
      end

      def confirm
        submit_checkout do |body|
          appointment_fields!(body, "selection", "confirmation")
          raise InvalidAppointmentInput unless confirmation?(body["confirmation"])
          confirm_price!(checkout_selection!(body.fetch("selection")), body["confirmation"])
        end
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:selection|bucket|confirmation|ticket)(?:\z|\[|%5b)/i ])
        super
      end

      def submit_checkout
        submit_appointment(invalid: "invalid_coordination_checkout", unavailable: UNAVAILABLE) do |session, id, body|
          session.transaction do |buyer, identity|
            raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id
            @flow = ::Appointments::CoordinatedCheckout.new(session)
            @id, @version = id, body.fetch("version")
            yield body
          end
        end
      rescue ::Appointments::Intake::Invalid => error
        if error.message == "请先验证下单账号的手机号"
          render_error(:unprocessable_content, "mobile_verification_required", "请先验证下单账号的手机号")
        else
          unavailable
        end
      rescue Marketing::Error, Points::Error, Memberships::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        unavailable
      end

      def unavailable
        render_error(:conflict, UNAVAILABLE, "暂时无法办理，请刷新原预约后核对")
      end

      def original
        Order.appointments.where(user_id: @user.id).find(@id)
      end

      def agreed_order!
        row = original
        raise InvalidAppointmentResult unless ::Appointments::Coordination.open?(row) && row.coordination["state"] == "agreed" &&
          row.lock_version == @version && !row.checkout && !row.expires_at && !row.payment_no && row.source["appid"] == row.app.appid
        row
      end

      def start(order) = Time.zone.iso8601(order.coordination.fetch("start_at"))

      def context(order)
        { service_version: order.service.lock_version, expected_price: order.item.fetch("price") }
      end

      def quote!(selection)
        quote = @flow.preview(@id, version: @version, **selection)
        order = agreed_order!
        [ order, quote, public_quote!(quote, selection, **context(order)) ]
      end

      def digest(order, selection, ticket)
        Checkout.fingerprint([ "coordination/checkout", @app.id, @user.id, @identity.id, order.id, order.order_no,
          order.app_id, @version, selection.sort, ticket ].to_json)
      end

      def confirm_price!(selection, confirmation)
        # Release the preview's shared worker locks before confirm! locks the
        # calendar exclusively. Keep the authenticated buyer locked throughout.
        before = quote = nil
        Order.transaction(requires_new: true) do
          before, quote = quote!(selection)
          raise InvalidAppointmentResult unless ActiveSupport::SecurityUtils.secure_compare(confirmation, digest(before, selection, quote.ticket))
          raise ActiveRecord::Rollback
        end
        saved = @flow.confirm!(@id, version: @version, ticket: quote.ticket)
        row = original
        verify_checkout!(before, saved, row, quote)
        AppointmentCoverTicket.new(row, @identity).store!(quote.ticket) if row.status == "pending_settlement"
        receipt!(row)
      end

      def verify_checkout!(before, saved, row, quote)
        raise InvalidAppointmentResult unless saved.is_a?(Order) && saved == row && row.lock_version == saved.lock_version &&
          appointment_integer?(row.lock_version, @version + 1) && row.app_id == before.app_id && row.source == before.source &&
          row.snapshot == before.snapshot && row.patient_id == before.patient_id && row.service_id == before.service_id &&
          row.coordination == before.coordination.merge("state" => "checkout") && row.scheduled_at == start(before) && !row.taker_id &&
          row.payment_status == "unpaid" && row.paid.zero? && !row.payment_no && !row.paid_at && row.refund_status == "none"
        terms = row.checkout
        raise InvalidAppointmentResult unless terms.is_a?(Hash) && terms.slice(*quote.terms.keys).eql?(quote.terms) &&
          terms["fingerprint"] == Checkout.fingerprint(quote.ticket) && terms["worker_user_id"] == before.coordination.fetch("taker_user_id") &&
          row.amount_due == quote.terms.fetch("payable")
        if row.amount_due.positive?
          deadline = Time.iso8601(terms.fetch("confirmed_at")) + terms.fetch("payment_minutes").minutes
          hold = ::Appointments::Reservation.hold(start(before), before.item.fetch("duration"))
          raise InvalidAppointmentResult unless row.status == "pending_payment" && row.expires_at == deadline && row.assignment["hold"] == hold
        else
          raise InvalidAppointmentResult unless row.status == "pending_settlement" && !row.expires_at && !row.assignment["hold"]
        end
      end
    end
  end
end
