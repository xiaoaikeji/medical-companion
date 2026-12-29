module Api
  module MiniProgram
    class PassGiftsController < BaseController
      wrap_parameters false
      class InvalidInput < StandardError; end
      class Unavailable < StandardError; end

      def preview = handle { offer }
      def create = handle("confirmation") { give! }
      def progress
        handle do
          state = result(latest || raise(Patients::Denied))
          @purchase_id ? state.merge(purchase_id: @purchase_id) : state
        end
      end

      def withdraw = handle("confirmation") { withdraw! }
      def inspect_gift = handle("share") { invitation }
      def receive = handle("share", "confirmation") { receive! }
      def receipt = handle("share") { claimed! }

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:confirmation|share)\z/i ])
        super
      end

      def handle(*keys)
        return head :not_found unless Marketing.plans == PeizhenMarketing
        @input = body!(keys)
        if keys.include?("share")
          event = unseal(@input["share"], "share")
          raise Patients::Denied unless event.is_a?(Integer)
          @gift = MarketingEvent.find_by!(id: event, kind: "plan", action: "gift")
          raise Patients::Denied if @gift.user_id == @user.id
          id, owner = @gift.pass_card_id, @gift.user_id
        elsif request.path_parameters.key?(:purchase_id)
          # A transferred card disappears from the purchaser's card list.
          @purchase_id = Directory.id(request.path_parameters[:purchase_id])
          raise Patients::Denied unless @purchase_id && @purchase_id <= AccountPagination::MAX_SAFE_INTEGER
          owner = @user.id
          id = PassCard.where(pass_purchase_id: PassPurchase.where(id: @purchase_id, user_id: owner).select(:id)).pick(:id)
        else
          id, owner = Directory.id(request.path_parameters[:id]), @user.id
        end
        raise Patients::Denied unless id && id <= AccountPagination::MAX_SAFE_INTEGER

        encoded = with_card(id, owner) do
          output = yield
          output == :expired ? :expired : ActiveSupport::JSON.encode(output)
        end
        raise Unavailable if encoded == :expired
        render json: encoded
      rescue InvalidInput
        render_error(:bad_request, "invalid_pass_gift", "请核对赠送或领取信息")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue Unavailable, Marketing::Error, Memberships::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique,
          ActiveRecord::StaleObjectError, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, KeyError, ArgumentError,
          TypeError, JSON::GeneratorError
        render_error(:conflict, "pass_gift_unavailable", "请刷新卡片，核对赠送状态")
      end

      def body!(keys)
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless body.is_a?(Hash) && body.keys.sort == keys.sort &&
          body.values.all? { |token| token.is_a?(String) && token.match?(/\A[A-Za-z0-9_-]{32,1024}\z/) }
        body
      rescue JSON::ParserError
        raise InvalidInput
      end

      # Lock the current binding before accounts, then both accounts in the
      # same order as Marketing.run. Recheck the live session before delivery.
      def with_card(id, owner)
        ApplicationRecord.transaction(requires_new: true) do
          @app.lock!("FOR SHARE")
          UserApp.for_app(@app).lock.find_by!(id: @identity.id, user_id: @user.id)
          Memberships::Rules.current(lock: true) if Memberships.enabled?
          accounts = User.where(id: [ owner, @user.id ]).order(:id).lock.index_by(&:id)
          Patients::Session.new(app: @app, token: session_token).transaction do |user, binding|
            raise Patients::Denied unless user.id == @user.id && binding.id == @identity.id
            @buyer = accounts.fetch(owner)
            @card = PassCard.lock.find_by!(id: id, pass_purchase_id: PassPurchase.where(user_id: owner).select(:id))
            @purchase = PassPurchase.lock.find_by!(id: @card.pass_purchase_id, user_id: owner)
            raise Patients::Denied if @purchase_id && @purchase.id != @purchase_id
            @card.association(:pass_purchase).target = @purchase
            yield
          end
        end
      end

      def cipher
        @cipher ||= ActiveSupport::MessageEncryptor.new(Rails.application.key_generator.generate_key("mini-program pass gift v1", 32),
          cipher: "aes-256-gcm", serializer: :json, url_safe: true)
      end

      def purpose(action)
        scope = [ action, @app.id ]
        scope += [ @identity.id, @user.id, @card.id ] unless action == "share"
        scope.to_json
      end

      def seal(data, action)
        cipher.encrypt_and_sign(data, purpose: purpose(action))
      end

      def unseal(token, action)
        cipher.decrypt_and_verify(token, purpose: purpose(action))
      rescue ActiveSupport::MessageEncryptor::InvalidMessage
        nil
      end

      def confirmation(data, action)
        return seal(data, action) unless @input.key?("confirmation")

        raise Unavailable unless unseal(@input["confirmation"], action) == data
        @input["confirmation"]
      end

      def gifts = @card.marketing_events.where(kind: "plan", action: "gift", user_id: @buyer.id)
      def latest = gifts.order(id: :desc).first

      def offer
        terms = terms!("inactive")
        settings = Setting.lock("FOR SHARE").find_by(key: "marketing_plan")&.settings || {}
        raise Unavailable unless settings.is_a?(Hash)
        hours = settings.fetch("gift_hours", 24)
        raise Unavailable unless duration?(hours)
        proof = digest([ terms, hours, latest&.id, @purchase.lock_version, @card.updated_at.iso8601(6) ])
        { id: @card.id, terms: terms, gift_hours: hours, confirmation: confirmation(proof, "give") }
      end

      def give!
        quote = offer
        deadline = [ quote[:gift_hours].hours.from_now, @card.activate_by ].compact.min.floor(3)
        number = "gift.#{SecureRandom.hex(20)}"
        ticket = Marketing::Passes.gift!(card: @card, user: @user, number: number, deadline: deadline)
        raise Unavailable unless verifier.verified(ticket, purpose: :gift) == [ @card.id, number, @user.id ]
        @card.reload
        event = PassGiftExpiry.current!(@card)
        raise Unavailable unless event.number == number && @card.gift_until == deadline
        result(event, expected: "pending")
      end

      def withdraw!
        id = unseal(@input["confirmation"], "withdraw")
        raise Unavailable unless id.is_a?(Integer)
        gift = gifts.find_by(id: id) || raise(Unavailable)
        state = status_of(gift)
        return result(gift) if state == "revoked"
        if state == "expired"
          PassGiftExpiry.call(gift.id)
          return :expired
        end
        raise Unavailable unless state == "pending"
        begin
          Marketing::Passes.withdraw!(card: @card, user: @user, number: gift.number)
        rescue Marketing::Denied
          @card.reload
          raise unless status_of(gift) == "expired"
          return :expired
        end
        @card.reload
        result(gift, expected: "revoked")
      end

      def deadline(gift)
        raise Unavailable unless gift.facts.is_a?(Hash) && gift.facts["card"] == @card.id &&
          gift.pass_card_id == @card.id && gift.user_id == @buyer.id && gift.facts["deadline"].is_a?(String)
        Time.iso8601(gift.facts["deadline"]).utc
      end

      def status_of(gift)
        cutoff = deadline(gift)
        events = MarketingEvent.where(kind: "plan", action: %w[receive withdraw gift_expired], number: gift.number).to_a
        if events.empty?
          raise Unavailable unless @card.gift_until && gift.number == @card.gift_key && PassGiftExpiry.current!(@card).id == gift.id &&
            @card.gift_until.floor(3) == cutoff.floor(3)
          return @card.gifting? ? "pending" : "expired"
        end
        event = events.first
        raise Unavailable unless events.one? && event.pass_card_id == @card.id && event.facts.is_a?(Hash) &&
          event.facts["card"] == @card.id && gift.number != @card.gift_key
        if event.action == "receive"
          raise Unavailable unless event.facts["owner"] == @buyer.id && event.user_id == @card.holder_id && event.user_id != @buyer.id
          return "claimed"
        end
        raise Unavailable unless event.user_id == @buyer.id
        return "revoked" if event.action == "withdraw"
        raise Unavailable unless event.facts["gift_event_id"] == gift.id && cutoff <= Time.current
        "expired"
      end

      def result(gift, expected: nil)
        state = status_of(gift)
        raise Unavailable if expected && expected != state
        pending = state == "pending"
        { id: @card.id, status: state, expires_at: deadline(gift).iso8601(3),
          share: (seal(gift.id, "share") if pending), confirmation: (seal(gift.id, "withdraw") if pending) }
      end

      def invitation
        raise Patients::Denied unless status_of(@gift) == "pending" && @buyer.status == "active"
        terms = terms!("gifting")
        raise Unavailable if @card.activate_by && @card.gift_until > @card.activate_by
        expires = deadline(@gift).iso8601(3)
        proof = digest([ @input["share"], @gift.id, terms, expires, @purchase.lock_version ])
        { terms: terms, expires_at: expires, confirmation: confirmation(proof, "receive") }
      end

      def verifier = Rails.application.message_verifier(:pass_gift)
      def digest(data) = Appointments::Checkout.fingerprint(data.to_json)

      def receive!
        invitation
        # Recover the domain ticket exclusively from the authenticated, locked
        # invitation. Its readable payload must never leave the server.
        ticket = verifier.generate([ @card.id, @gift.number, @buyer.id ], purpose: :gift, expires_at: @card.gift_until)
        Marketing::Passes.receive!(token: ticket, user: @user)
        @card.reload
        claimed!
      end

      def claimed!
        raise Patients::Denied unless @card.holder_id == @user.id && status_of(@gift) == "claimed"
        { id: @card.id, status: "claimed" }
      end

      def duration?(value) = value.is_a?(Integer) && value.between?(1, 99_999)
      def quantity?(value) = value.is_a?(Integer) && value.between?(1, 2_147_483_647)
      def name?(value) = value.is_a?(String) && value.present?

      def terms!(status)
        rules = @purchase.snapshot
        raise Unavailable unless @card.holder_id == @buyer.id && @purchase.state == "paid" && @purchase.paid_at &&
          @purchase.paid.is_a?(Integer) && @purchase.paid >= 0 && @purchase.payment.is_a?(Hash) && !@purchase.payment["issue"] &&
          rules.is_a?(Hash) && rules["due"].eql?(@purchase.paid) && rules["gift"] == true && rules["activation"] == "first" && name?(rules["name"]) &&
          duration?(rules["days"]) && !@card.activated_at && !@card.expires_at &&
          (@card.gift_key.nil? == @card.gift_until.nil?) && (!@card.activate_by || @card.activate_by.future?) &&
          @purchase.refund.is_a?(Hash) && @purchase.refund_items.is_a?(Array) && @purchase.refund_items.all?(Hash) &&
          !@card.refund_pending?
        groups = rules["groups"]
        raise Unavailable unless groups.is_a?(Hash) && groups.any? && groups.values.all?(Hash) &&
          groups.values.all? { |g| quantity?(g["units"]) && name?(g["title"]) } &&
          groups.values.pluck("title").uniq.length == groups.length
        @card.pass_entries.each do |entry|
          next if entry.state == "closed"
          raise Unavailable unless entry.kind == "refund" && entry.state.in?(%w[failed confirmed]) && groups.key?(entry.bucket)
        end
        left = @card.remaining
        parts = groups.map { |key, group| group_terms(group, left.fetch(key)) }
        raise Unavailable unless @card.status == status
        { name: rules["name"], activation: "first", activate_by: @card.activate_by&.utc&.iso8601(3), days: rules["days"], groups: parts }
      end

      def group_terms(group, remaining)
        items, names, durations, minutes = group.values_at("items", "names", "durations", "minutes")
        raise Unavailable unless remaining.between?(0, group["units"]) && items.is_a?(Array) && items.any? && items.uniq == items &&
          names.is_a?(Hash) && durations.is_a?(Hash) && (minutes.nil? || quantity?(minutes))
        services = items.map do |code|
          raise Unavailable unless name?(code) && name?(names[code]) && quantity?(durations[code]) &&
            (minutes.nil? || durations[code] == minutes)
          { name: names[code], duration_minutes: durations[code] }
        end
        { title: group["title"], units: group["units"], remaining: remaining, duration_minutes: minutes, services: services }
      end
    end
  end
end
