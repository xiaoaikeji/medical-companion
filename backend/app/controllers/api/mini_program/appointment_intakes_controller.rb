module Api
  module MiniProgram
    class AppointmentIntakesController < BaseController
      include AppointmentIntakeInput
      wrap_parameters false

      Intake = ::Appointments::Intake
      Checkout = ::Appointments::Checkout

      def options = intake(:options)
      def preview = intake(:preview)
      def create = intake(:create)

      private

      def intake(stage)
        intake_input!(stage)
        session = Patients::Session.new(app: @app, token: session_token)
        @intake = Intake.new(session)
        encoded, status = session.transaction do |buyer, identity|
          raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id
          result = case stage
          when :options then options!(@intake.options(**arguments))
          when :preview then preview!
          when :create then record!
          end
          [ ActiveSupport::JSON.encode(result), :ok ]
        rescue Intake::Duplicate => error
          [ ActiveSupport::JSON.encode(duplicate_warning!(error)), :conflict ]
        end
        raise InvalidAppointmentResult unless encoded
        render json: encoded, status: status
      rescue InvalidAppointmentInput
        render_error(:bad_request, "invalid_appointment_input", "请核对预约输入")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue Intake::Invalid => error
        intake_error(error)
      rescue InvalidAppointmentResult, Catalog::Error, Marketing::Error, Points::Error, Memberships::Error,
          ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ActiveRecord::StaleObjectError, ActiveRecord::Deadlocked,
          ActiveRecord::LockWaitTimeout, KeyError, TypeError, ArgumentError, JSON::GeneratorError
        unavailable
      end

      # Intake uses one exception type for these prompts. Never forward an
      # unrecognized service exception, receipt, or validation payload.
      def intake_error(error)
        case error.message
        when "请先验证下单账号的手机号"
          render_error(:unprocessable_content, "mobile_verification_required", "请先验证下单账号的手机号")
        when "请核对本单联系人"
          render_error(:unprocessable_content, "emergency_contact_required", "该项目需要紧急联系人")
        when "该时段暂时无人可接，可改时间或提交客服协调，暂不收费"
          render_error(:conflict, "coordination_available", "该时段暂时无人可接，可改时间或提交客服协调，暂不收费")
        else
          unavailable
        end
      end

      def unavailable
        render_error(:conflict, "appointment_unavailable", "请核对原单、预约条件和结算选择后重新试算")
      end

      def arguments
        { key: @key, values: @values, duplicate_ticket: duplicate_ticket! }
      end

      # The original warning is reproducible only for the same buyer, app,
      # draft and unchanged overlapping orders. Intake also requires a new key.
      def duplicate_ticket!
        return unless @duplicate

        @intake.options(key: @duplicate["key"], values: @values)
        raise InvalidAppointmentResult
      rescue Intake::Duplicate => error
        verify!(@duplicate["confirmation"], duplicate_digest(error))
        error.ticket
      end

      def duplicate_digest(error)
        raise InvalidAppointmentResult unless text_field?(error.ticket)
        Checkout.fingerprint([ "duplicate", @app.id, @user.id, error.ticket ].to_json)
      end

      def duplicate_warning!(error)
        entries = error.orders
        raise InvalidAppointmentResult unless entries.is_a?(Array) && entries.any? &&
          entries.all? { |item| item.is_a?(Hash) && appointment_duplicate?(item.stringify_keys) }
        orders = Order.appointments.where(user_id: @user.id, patient_id: @values[:patient_id], service_id: @values[:service_id],
          id: entries.pluck(:order_id)).order(:id).lock("FOR SHARE NOWAIT").pluck(:id, :order_no, :lock_version)
        raise Patients::Denied unless orders == entries.map { |item| item.values_at(:order_id, :number, :version) }
        { code: "duplicate_appointment", message: "已有预约时间重叠，请先查看原单并确认是否另约",
          duplicates: entries.map { |item| item.slice(:number, :version) }, duplicate_confirmation: duplicate_digest(error) }
      end

      def options!(result)
        check_context!(result)
        return { coordinating: true, cash: [], cards: [] } if result == :coordinating

        { coordinating: false }.merge(checkout_options!(result, at: @values[:at], service_version: @values[:service_version]))
      end

      def check_context!(result)
        raise InvalidAppointmentResult unless @values[:accept_coordination] == (result == :coordinating)
        return unless @values[:emergency_contact]

        service = Service.find_by!(id: @values[:service_id], lock_version: @values[:service_version])
        raise InvalidAppointmentInput unless service.rules["emergency_contact_required"]
      end

      def preview!
        quote = current_quote!(arguments)
        priced = quote != :coordinating
        { coordinating: !priced, selection: @selection, quote: (public_quote!(quote, @selection, service_version: @values[:service_version]) if priced),
          confirmation: confirmation(@app.id, priced ? Checkout.fingerprint(quote.ticket) : nil) }
      end

      def current_quote!(args)
        quote = @intake.preview(**args, **(@selection || {}))
        check_context!(quote)
        quote
      end

      # A coordination request has no price ticket. Sign the full intent for
      # either path. Only a digest leaves this process, never contact data.
      def confirmation(app_id, fingerprint)
        draft = @values.sort.map { |key, value| [ key, value.is_a?(Hash) ? value.sort : value ] }
        facts = [ app_id, @user.id, @key, Checkout.fingerprint(draft.to_json), @selection&.sort, @duplicate&.sort, fingerprint ]
        Checkout.fingerprint(Rails.application.message_verifier("appointment-intake-confirmation").generate(facts))
      end

      def verify!(input, expected)
        raise InvalidAppointmentResult unless ActiveSupport::SecurityUtils.secure_compare(input, expected)
      end

      def record!
        # The authenticated buyer lock serializes both app entrances. For a
        # retry, Intake checks the saved request digest without repricing.
        prior = Order.appointments.lock.find_by(user_id: @user.id, idempotency_key: @key)
        if prior
          fingerprint = prior.checkout&.fetch("fingerprint") if @selection
          verify!(@confirmation, confirmation(prior.app_id, fingerprint))
          row = @intake.record!(key: @key, values: @values)
          raise InvalidAppointmentResult unless row == prior
          return receipt!(prior)
        end

        args = arguments
        # Release the read-only preview's shared staff locks before record!
        # takes its own exclusive locks. Two buyers may choose the same worker.
        # The outer session still owns the buyer and idempotency check.
        quote = nil
        Order.transaction(requires_new: true) do
          quote = current_quote!(args)
          raise ActiveRecord::Rollback
        end
        unless quote == :coordinating
          public_quote!(quote, @selection, service_version: @values[:service_version])
          ticket = quote.ticket
          fingerprint = Checkout.fingerprint(ticket)
        end
        verify!(@confirmation, confirmation(@app.id, fingerprint))
        saved = @intake.record!(**args, ticket: ticket)
        raise InvalidAppointmentResult unless saved.is_a?(Order) && saved.persisted?
        row = Order.appointments.where(user_id: @user.id, app_id: @app.id, idempotency_key: @key).find(saved.id)
        verify_order!(row, quote, fingerprint)
        AppointmentCoverTicket.new(row, @identity).store!(ticket) if row.status == "pending_settlement"
        receipt!(row)
      end

      def verify_order!(row, quote, fingerprint)
        raise InvalidAppointmentResult unless row.source["appid"] == @app.appid && row.service_id == @values[:service_id] &&
          row.patient_id == @values[:patient_id] && row.scheduled_at == @values[:at] && row.hospital_id == @values[:hospital_id] &&
          row.assignment["requested_taker_id"] == @values[:requested_taker_id] && row.payment_status == "unpaid" &&
          row.paid.zero? && row.payment_no.nil? && row.refund_status == "none" && !row.taker_id
        raise InvalidAppointmentResult unless row.item["version"] == @values[:service_version] &&
          row.snapshot["selected_skill_ids"] == @values[:selected_skill_ids] &&
          row.details["hospital_name"] == @values[:hospital_name]&.strip && row.details["address"] == @values[:address]&.strip
        %i[contact emergency_contact].each do |field|
          raise InvalidAppointmentResult unless row.details[field.to_s] == @values[field]&.stringify_keys&.transform_values(&:strip)
        end
        if quote == :coordinating
          raise InvalidAppointmentResult unless row.status == "coordinating" && !row.priced? && !row.checkout && !row.expires_at
        else
          due = quote.terms.fetch("payable")
          state = due.positive? ? "pending_payment" : "pending_settlement"
          raise InvalidAppointmentResult unless row.status == state && row.amount_due == due && row.expires_at.present? == due.positive? &&
            row.checkout.is_a?(Hash) && row.checkout["fingerprint"] == fingerprint && row.checkout.slice(*quote.terms.keys).eql?(quote.terms)
        end
      end
    end
  end
end
