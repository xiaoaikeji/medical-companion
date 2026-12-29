module Api
  module MiniProgram
    class PurchaseRefundActionsController < BaseController
      wrap_parameters false
      class InvalidInput < StandardError; end
      class Unavailable < StandardError; end

      BALANCE = %w[paid_cents refunded_cents reserved_cents ceiling_cents].freeze
      FLAGS = %w[used occupied expired].freeze
      MAX = AccountPagination::MAX_SAFE_INTEGER

      def fee_preview = process_refund(fee: true, preview: true)
      def fee_request = process_refund(fee: true, preview: false)
      def pass_preview = process_refund(fee: false, preview: true)
      def pass_request = process_refund(fee: false, preview: false)

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:reason|confirmation)\z/i ])
        super
      end

      def process_refund(fee:, preview:)
        return head :not_found unless fee ? Memberships.policy == PeizhenMemberships : Marketing.plans == PeizhenMarketing
        id = Directory.id(request.path_parameters[:id])
        return head :not_found unless id && id <= MAX

        @session = Patients::Session.new(app: @app, token: session_token)
        @flow = fee ? MembershipFees::Request : PassSales::Request
        @fee = fee
        input = body!
        encoded = with_purchase(id) do |row, identity|
          raise Patients::Denied unless row.user_id == @user.id && identity.id == @identity.id && row.app_id
          pattern = fee ? BusinessNumber::FORMAT : PassPurchasesController::NUMBER_PATTERN
          raise Unavailable unless pattern.match?(row.number) && row.paid.is_a?(Integer) && row.paid.between?(0, MAX)
          fields = preview ? estimate!(row, input) : submit!(row, input)
          ActiveSupport::JSON.encode(fields.merge(id: id, number: row.number, kind: kind(row)))
        end
        render json: encoded
      rescue InvalidInput
        render_error(:bad_request, "invalid_purchase_refund", "请核对本次退款申请")
      rescue Patients::Denied, Memberships::Denied, Marketing::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue Unavailable, ActiveSupport::MessageEncryptor::InvalidMessage, Memberships::Error, Catalog::Error, Marketing::Error,
          Payments::Error, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError,
          ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid, KeyError, TypeError, ArgumentError, JSON::GeneratorError
        render_error(:conflict, "purchase_refund_unavailable", "请核对原购买记录和退款进度")
      end

      def with_purchase(id, &work)
        unless @fee
          return PassRefundBindings.owned(@session, PassPurchase.where(id: id), &work)
        end

        # Lock relevant fee bindings in the session's canonical order before
        # the buyer. The original purchase may belong to another app.
        resolve = lambda do |buyer_id|
          fees = MembershipRecord.fees.where(user_id: buyer_id)
          target = fees.find(id)
          current = MembershipEvent.where(user_id: buyer_id).where.not(qualification: nil).order(id: :desc).pick(:qualification)
          raise Unavailable unless target.data.is_a?(Hash) && (current.nil? || current.is_a?(Hash))
          related = [ target.data.dig("previous", "purchase"), current&.fetch("purchase", nil) ].compact
          [ target.fee, *fees.where(number: related).pluck(:fee) ].map do |fee|
            raise Unavailable unless fee.is_a?(Hash) && fee["identity_id"].is_a?(Integer)
            fee.fetch("identity_id")
          end.uniq
        end
        @session.transaction(resolve_binding_ids: resolve) do |buyer, identity|
          raise Unavailable unless Setting.where(key: "membership").lock("FOR KEY SHARE").pick(:id)
          row = MembershipRecord.fees.where(user_id: buyer.id).lock.find(id)
          work.call(row, identity)
        end
      end

      def body!
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless body.is_a?(Hash)
        body
      rescue JSON::ParserError
        raise InvalidInput
      end

      def kind(row)
        return row.paid.zero? ? "fee_exit" : "fee" if @fee
        row.paid.zero? ? "pass_benefit" : "pass"
      end

      def cipher
        secret = Rails.application.key_generator.generate_key("mini-program buyer purchase refund v1", 32)
        ActiveSupport::MessageEncryptor.new(secret, cipher: "aes-256-gcm", serializer: :json, url_safe: true)
      end

      def purpose(row)
        [ @flow.name, @app.id, @identity.id, @user.id, row.id, row.app_id, row.number, kind(row) ].to_json
      end

      def options!(row, input)
        requested = input["requested_cents"]
        fields = []
        if input.key?("requested_cents")
          raise InvalidInput unless requested.is_a?(Integer) && requested.between?(1, @fee ? 9_999_999_999 : 999_999_999_999)
          fields << "requested_cents"
        end
        if @fee
          raise InvalidInput unless input.keys.sort == [ "intent", *fields ] && %w[end retain balance].include?(input["intent"])
          return { intent: input["intent"], requested_cents: requested }
        end

        action = input["action"]
        fields << "groups" if action == "revoke_groups"
        raise InvalidInput unless %w[keep void revoke_groups].include?(action) && input.keys.sort == [ "action", *fields.sort ]
        counts = action == "revoke_groups" ? counts!(row, input["groups"]) : {}
        { action: action, counts: counts, requested_cents: requested }
      end

      # Group keys are private. Resolve unique, exact names only on this card's
      # immutable purchase snapshot, never on today's catalog or the holder.
      def titles!(row)
        groups = row.snapshot.fetch("groups")
        raise Unavailable unless groups.is_a?(Hash) && groups.any?
        raise Unavailable unless groups.values.all? { |spec| spec.is_a?(Hash) }
        titles = groups.transform_values { |spec| spec.fetch("title") }
        raise Unavailable unless titles.values.all? { |title| title.is_a?(String) && title.present? } && titles.invert.size == titles.size
        titles
      end

      def counts!(row, entries)
        raise InvalidInput unless entries.is_a?(Array) && entries.any?
        keys = titles!(row).invert
        entries.each_with_object({}) do |item, counts|
          raise InvalidInput unless item.is_a?(Hash) && item.keys.sort == %w[count title] && keys.key?(item["title"]) &&
            item["count"].is_a?(Integer) && item["count"].between?(1, MAX)
          key = keys.fetch(item["title"])
          raise InvalidInput if counts.key?(key)
          counts[key] = item["count"]
        end
      end

      def estimate!(row, input)
        options = options!(row, input)
        result = @flow.preview(@session, row.id, **options)
        cash = cash!(row, result.fetch("cash"), options[:requested_cents])
        details = if @fee
          raise Unavailable unless result["intent"] == options[:intent]
          { intent: result["intent"], blocked: result["blocked"].present? }
        else
          card!(row, result.fetch("card"), options)
        end
        ticket = result.fetch("ticket")
        raise Unavailable unless ticket.is_a?(String) && ticket.present?
        proof = { ticket: ticket, input: options, ceiling: cash.fetch("ceiling_cents") }
        token = cipher.encrypt_and_sign(proof, purpose: purpose(row), expires_in: 15.minutes)
        raise Unavailable if token.bytesize > 65_536
        details.merge(cash: cash, confirmation: token)
      end

      def cash!(row, cash, requested)
        keys = BALANCE + %w[requested_cents suggested_cents]
        keys << "reference_cents" unless @fee
        raise Unavailable unless keys.all? { |key| cash.key?(key) } &&
          BALANCE.all? { |k| cash[k].is_a?(Integer) && cash[k].between?(0, MAX) } &&
          cash["paid_cents"] == row.paid && cash["refunded_cents"] == row.refunded &&
          row.paid - row.refunded - cash["reserved_cents"] == cash["ceiling_cents"] && cash["requested_cents"].eql?(requested)
        suggestion, reference = cash.values_at("suggested_cents", "reference_cents")
        raise Unavailable unless (suggestion.nil? || (suggestion.is_a?(Integer) && suggestion.between?(1, cash["ceiling_cents"]))) &&
          (reference.nil? || (reference.is_a?(Integer) && reference.between?(0, MAX))) &&
          (row.paid.positive? || [ requested, suggestion, reference ].all?(&:nil?))
        cash.slice(*keys)
      end

      def card!(row, card, options)
        left, selected = card.values_at("remaining", "counts")
        titles = titles!(row)
        raise Unavailable unless card["action"] == options[:action] && FLAGS.all? { |flag| [ true, false ].include?(card[flag]) } &&
          left.is_a?(Hash) && left.keys.sort == titles.keys.sort && selected.is_a?(Hash) &&
          left.values.all? { |n| n.is_a?(Integer) && n.between?(0, MAX) } &&
          selected == (options[:action] == "void" ? left.select { |_, n| n.positive? } : options[:counts])
        groups = titles.map do |key, title|
          remaining, count = left.fetch(key), selected.fetch(key, 0)
          raise Unavailable unless count.is_a?(Integer) && count.between?(0, remaining)
          { title: title, remaining: remaining, count: count }
        end
        card.slice(*FLAGS).merge(action: card["action"], groups: groups)
      end

      def submit!(row, input)
        token = input["confirmation"]
        raise InvalidInput unless input.keys.sort == %w[confirmation reason] && token.is_a?(String) && token.present? && token.bytesize <= 65_536
        note = reason!(input["reason"])
        proof = cipher.decrypt_and_verify(token, purpose: purpose(row)) || raise(Unavailable)
        result = @flow.request!(@session, row.id, ticket: proof.fetch("ticket"), reason: note)
        receipt!(row.reload, result, proof, note)
      end

      def reason!(text)
        ::Appointments::Change.note(text)
      rescue Catalog::Error
        raise InvalidInput
      end

      def receipt!(row, result, proof, note)
        raise Unavailable unless result.is_a?(Hash) && result["refund_no"].is_a?(String) && result["refund_no"].present?
        matches = row.refund_items.select { |item| item["refund_no"] == result.fetch("refund_no") }
        raise Unavailable unless matches.one?
        item = matches.first
        input = proof.fetch("input")
        requested = input["requested_cents"]
        amount = [ requested, proof.fetch("ceiling") ].compact.min if row.paid.positive?
        raise Unavailable unless result == @flow.public_result(item) && item["kind"] == kind(row) &&
          item["applicant_id"] == @user.id && item["identity_id"] == @identity.id && @flow.note(row, item) == note &&
          item["payment_no"] == row.payment_no && item["transaction_no"] == row.payment["transaction_no"] &&
          item["requested_cents"].eql?(requested) && item["amount_cents"].eql?(amount) &&
          (@fee ? item["intent"] == input["intent"] : item["input"] == input) && !item["attempted"] && !item["issue"]
        automatic = !@fee && row.paid.positive? && item["decision"] == "auto_unused" && item.dig("approval", "method") == "auto_unused"
        raise Unavailable unless item["status"] == "requested" || (item["status"] == "approved" && automatic)
        { status: item["status"], requested_at: Time.iso8601(item.fetch("requested_at")).utc.iso8601(3), requested_cents: requested }
      end
    end
  end
end
