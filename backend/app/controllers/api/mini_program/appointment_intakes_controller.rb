module Api
  module MiniProgram
    class AppointmentIntakesController < BaseController
      include AppointmentIntakeInput
      wrap_parameters false

      Intake = ::Appointments::Intake
      Checkout = ::Appointments::Checkout
      Pricing = ::Appointments::Pricing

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

        raise InvalidAppointmentResult unless result.is_a?(Hash) && result[:cash].is_a?(Array) && result[:cards].is_a?(Array)
        { coordinating: false, cash: result[:cash].map { |option| option!(option, false) },
          cards: result[:cards].map { |option| option!(option, true) } }
      end

      def check_context!(result)
        raise InvalidAppointmentResult unless @values[:accept_coordination] == (result == :coordinating)
        return unless @values[:emergency_contact]

        service = Service.find_by!(id: @values[:service_id], lock_version: @values[:service_version])
        raise InvalidAppointmentInput unless service.rules["emergency_contact_required"]
      end

      def option!(option, card)
        raise InvalidAppointmentResult unless option.is_a?(Pricing::Quote) && option.terms.is_a?(Hash)
        terms = option.terms
        selection = { choice: terms["choice"], use_points: terms.fetch("use_points", false), coupon_id: terms["coupon_id"],
          card_id: terms["card_id"], bucket: terms["bucket"] }
        raise InvalidAppointmentResult unless valid_selection?(selection) && card == (selection[:choice] == "card")
        if option.ticket.nil?
          raise InvalidAppointmentResult unless text_field?(terms["error"])
          return { selection: selection, quote: nil, error: option_error(terms) }
        end

        { selection: selection, quote: public_quote!(option, selection), error: nil }
      end

      def option_error(terms)
        return "本次不能同时使用该券和积分" if terms["error"].start_with?("该券不能同时抵扣")
        return "本次暂无可抵扣的积分" if terms["use_points"]
        case terms["choice"]
        when "card" then @values[:at] ? "请核对卡的有效期、项目和余次" : "用卡前请先确定服务开始时间"
        when "coupon" then "请核对券的使用范围、门槛和有效期"
        when "member" then "本次不满足会员减免条件"
        else "该选项暂不可用"
        end
      end

      def public_quote!(offer, selection)
        raise InvalidAppointmentResult unless offer.is_a?(Pricing::Quote) && offer.terms.is_a?(Hash) && text_field?(offer.ticket)
        terms = offer.terms
        card = selection[:choice] == "card"
        price, discount, points, offset, payable = terms.values_at("price", "discount", "points", "offset", "payable")
        minutes, available = terms.values_at("payment_minutes", "available")
        raise InvalidAppointmentResult unless terms["service_version"].eql?(@values[:service_version]) &&
          selection.all? { |k, v| terms.fetch(k.to_s, k == :use_points ? false : nil).eql?(v) } &&
          [ price, discount, points, offset, payable ].all? { |amount| appointment_integer?(amount) } &&
          (payable.positive? ? appointment_integer?(minutes, 1) : minutes.nil?) && selection[:use_points] == points.positive? &&
          (available.nil? || appointment_integer?(available, points))
        if card
          raise InvalidAppointmentResult unless [ discount, points, offset, payable ].all?(&:zero?) && terms["units"].eql?(1) &&
            appointment_integer?(terms["remaining"], 1) && text_field?(terms["name"]) && text_field?(terms["group"]) &&
            [ true, false ].include?(terms["activated"])
          expiry = terms["expires_at"]
        else
          raise InvalidAppointmentResult unless price - discount - offset == payable
          if selection[:choice] == "coupon"
            raise InvalidAppointmentResult unless text_field?(terms["coupon_name"])
            expiry = terms.fetch("coupon_expires_at")
          end
        end
        { price_cents: price, discount_cents: discount, points: points, available_points: available, offset_cents: offset,
          payable_cents: payable, payment_minutes: minutes, coupon_name: (terms["coupon_name"] if selection[:choice] == "coupon"),
          card_name: (terms["name"] if card), group: (terms["group"] if card), remaining: (terms["remaining"] if card),
          units: (terms["units"] if card), activated: (terms["activated"] if card),
          expires_at: (appointment_time!(Time.iso8601(expiry)) if expiry) }
      end

      def preview!
        quote = current_quote!(arguments)
        priced = quote != :coordinating
        { coordinating: !priced, selection: @selection, quote: (public_quote!(quote, @selection) if priced),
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
          public_quote!(quote, @selection)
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

      def receipt!(row)
        raise InvalidAppointmentResult unless appointment_number?(row.order_no) && appointment_integer?(row.lock_version) &&
          Order::STATES.key?(row.status) && Order::PAYMENT_LABELS.key?(row.payment_label_key) &&
          (row.amount_due.nil? || appointment_integer?(row.amount_due))
        { number: row.order_no, version: row.lock_version, status: row.status, payment_status: row.payment_label_key,
          amount_due: row.amount_due, scheduled_at: (appointment_time!(row.scheduled_at) if row.scheduled_at),
          expires_at: (appointment_time!(row.expires_at) if row.expires_at) }
      end
    end
  end
end
