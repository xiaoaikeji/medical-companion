module Api
  module MiniProgram
    class PassCardsController < BaseController
      include AccountPagination
      wrap_parameters false

      ISSUED_STATES = %w[paid refunded retired].freeze

      class InvalidPassCard < StandardError; end

      def index
        return head :not_found unless Marketing.plans == PeizhenMarketing

        scope = PassCard.where(pass_purchase_id: PassPurchase.where(state: ISSUED_STATES))
        render_account_page(scope, "套餐卡", owner_key: :holder_id) do |page|
          preload(page, :pass_purchase, PassPurchase.select(:id, :state, :snapshot, :refund))
          preload(page, :pass_entries, PassEntry.select(:id, :pass_card_id, :bucket, :units, :state))
          now = Time.current
          page.map { |card| serialize(card, now) }
        end
      rescue InvalidPassCard
        render_error(:conflict, "pass_card_unavailable", "套餐卡信息异常，请稍后重试")
      end

      private

      def preload(page, association, scope)
        ActiveRecord::Associations::Preloader.new(records: page, associations: association, scope: scope).call
      end

      def serialize(card, now)
        purchase = card.pass_purchase
        raise InvalidPassCard unless card.id.between?(1, MAX_SAFE_INTEGER) && purchase && ISSUED_STATES.include?(purchase.state)
        raise InvalidPassCard unless purchase.snapshot.is_a?(Hash) && purchase.refund.is_a?(Hash)
        raise InvalidPassCard unless purchase.refund_items.is_a?(Array) && purchase.refund_items.all?(Hash)
        raise InvalidPassCard if card.gift_key.present? && !card.gift_until
        raise InvalidPassCard if card.activated_at && card.expires_at && card.activated_at > card.expires_at

        name = purchase.snapshot["name"]
        raise InvalidPassCard unless name.is_a?(String) && name.present?

        # Validate the ledger before status also reads it. Frozen cards keep their book balance.
        groups = serialize_groups(card)
        {
          id: card.id, name: name, status: card.status(now),
          activate_by: card.activate_by&.utc&.iso8601(3),
          activated_at: card.activated_at&.utc&.iso8601(3),
          expires_at: card.expires_at&.utc&.iso8601(3),
          groups: groups
        }
      end

      def serialize_groups(card)
        groups = card.pass_purchase.snapshot["groups"]
        raise InvalidPassCard unless groups.is_a?(Hash) && groups.any?
        groups.each do |key, spec|
          raise InvalidPassCard unless key.present? && spec.is_a?(Hash)
          raise InvalidPassCard unless spec["units"].is_a?(Integer) && spec["units"].between?(1, MAX_SAFE_INTEGER)
        end
        card.pass_entries.each do |entry|
          raise InvalidPassCard if entry.state.in?(%w[held confirmed]) && !groups.key?(entry.bucket)
        end

        left = card.remaining
        groups.map do |key, spec|
          title = spec.fetch("title", key)
          units = spec["units"]
          remaining = left.fetch(key)
          raise InvalidPassCard unless title.is_a?(String) && title.present? && remaining.between?(0, units)

          { title: title, units: units, remaining: remaining }
        end
      end
    end
  end
end
