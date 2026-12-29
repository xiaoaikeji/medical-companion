module Api
  module MiniProgram
    # The two entry points share a selection and a public price projection.
    # Each caller supplies the service version checked by its own workflow.
    module AppointmentCheckoutFields
      include AppointmentSubmission

      Pricing = ::Appointments::Pricing
      SELECTION = %w[choice use_points coupon_id card_id bucket].freeze

      private

      def require_fields!(object, fields)
        raise InvalidAppointmentInput unless object.is_a?(Hash) && object.keys.sort == fields.sort
      end

      def text_field?(value) = value.is_a?(String) && value.strip.present? && !value.include?("\0")
      def confirmation?(value) = value.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(value)

      def checkout_selection!(raw)
        require_fields!(raw, SELECTION)
        selection = raw.symbolize_keys
        raise InvalidAppointmentInput unless valid_selection?(selection)
        selection
      end

      def valid_selection?(choice)
        return false unless %i[coupon_id card_id].all? { |field| choice[field].nil? || appointment_integer?(choice[field], 1) }
        return false unless choice[:bucket].nil? || text_field?(choice[:bucket])
        ::Appointments::Pricing.select(**choice)
        true
      rescue ::Appointments::Pricing::Changed
        false
      end

      def checkout_options!(result, at:, **context)
        raise InvalidAppointmentResult unless result.is_a?(Hash) && result[:cash].is_a?(Array) && result[:cards].is_a?(Array)
        { cash: result[:cash].map { |option| option!(option, false, at, **context) },
          cards: result[:cards].map { |option| option!(option, true, at, **context) } }
      end

      def option!(option, card, at, **context)
        raise InvalidAppointmentResult unless option.is_a?(Pricing::Quote) && option.terms.is_a?(Hash)
        terms = option.terms
        selection = { choice: terms["choice"], use_points: terms.fetch("use_points", false), coupon_id: terms["coupon_id"],
          card_id: terms["card_id"], bucket: terms["bucket"] }
        raise InvalidAppointmentResult unless valid_selection?(selection) && card == (selection[:choice] == "card")
        if option.ticket.nil?
          raise InvalidAppointmentResult unless text_field?(terms["error"])
          return { selection: selection, quote: nil, error: option_error(terms, at) }
        end

        { selection: selection, quote: public_quote!(option, selection, **context), error: nil }
      end

      def option_error(terms, at)
        return "本次不能同时使用该券和积分" if terms["error"].start_with?("该券不能同时抵扣")
        return "本次暂无可抵扣的积分" if terms["use_points"]
        case terms["choice"]
        when "card" then at ? "请核对卡的有效期、项目和余次" : "用卡前请先确定服务开始时间"
        when "coupon" then "请核对券的使用范围、门槛和有效期"
        when "member" then "本次不满足会员减免条件"
        else "该选项暂不可用"
        end
      end

      def public_quote!(offer, selection, service_version:, expected_price: nil)
        raise InvalidAppointmentResult unless offer.is_a?(Pricing::Quote) && offer.terms.is_a?(Hash) && text_field?(offer.ticket)
        terms = offer.terms
        card = selection[:choice] == "card"
        price, discount, points, offset, payable = terms.values_at("price", "discount", "points", "offset", "payable")
        minutes, available = terms.values_at("payment_minutes", "available")
        raise InvalidAppointmentResult unless terms["service_version"].eql?(service_version) && (expected_price.nil? || price.eql?(expected_price)) &&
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
