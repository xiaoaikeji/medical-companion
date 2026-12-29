module Api
  module MiniProgram
    class PassCardsController < BaseController
      include AccountPagination
      include BenefitScope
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

      def show
        return head :not_found unless Marketing.plans == PeizhenMarketing
        read_scope do
          id = scope_id!(request.path_parameters[:id])
          card = PassCard.lock("FOR SHARE NOWAIT").find_by!(id: id, holder_id: @user.id)
          purchase = PassPurchase.select(:id, :state, :snapshot, :refund).lock("FOR SHARE NOWAIT")
            .find_by!(id: card.pass_purchase_id, state: ISSUED_STATES)
          card.association(:pass_purchase).target = purchase
          preload([ card ], :pass_entries, PassEntry.select(:id, :pass_card_id, :bucket, :units, :state, :kind))
          card_scope(card)
        end
      end

      private

      def card_scope(card)
        terms = card.pass_purchase.snapshot
        raise InvalidScope unless terms.is_a?(Hash) && terms["groups"].is_a?(Hash)
        activation, days = terms.values_at("activation", "days")
        raise InvalidScope unless activation.in?(%w[first purchase]) && scope_count?(days) && days <= 99_999 &&
          card.activated_at.nil? == card.expires_at.nil? && (activation == "first" || card.activated_at)
        raise InvalidScope if card.activated_at && card.activated_at >= card.expires_at
        charges = charges_by_group(card)
        raise InvalidScope unless (charges.keys - terms["groups"].keys).empty?
        raise InvalidScope unless terms["groups"].values.all? { |group| group.is_a?(Hash) && scope_name?(group["title"]) }
        result = serialize(card, Time.current)
        groups = result.fetch(:groups)
        raise InvalidScope unless groups.pluck(:title).uniq.size == groups.size
        terms["groups"].each_with_index do |(key, group), index|
          entries = charges.fetch(key, [])
          held = entries.sum { |entry| entry.state == "held" ? entry.units : 0 }
          used = entries.count { |entry| entry.kind == "use" && entry.state == "confirmed" }
          refunded = entries.sum { |entry| entry.kind == "refund" && entry.state == "confirmed" ? entry.units : 0 }
          item = groups.fetch(index)
          raise InvalidScope unless item[:remaining] + held + used + refunded == item[:units]
          item.merge!(group_services(group), held: held, used: used, refunded: refunded)
        end
        result.merge(activation: activation, days: days)
      rescue InvalidPassCard
        raise InvalidScope
      end

      def charges_by_group(card)
        card.pass_entries.select do |entry|
          valid = case entry.kind
          when "use" then entry.units == 1 && entry.state.in?(%w[held confirmed closed returned])
          when "refund" then scope_count?(entry.units) && entry.state.in?(%w[held confirmed closed failed])
          end
          raise InvalidScope unless valid
          entry.state.in?(%w[held confirmed])
        end.group_by(&:bucket)
      end

      def group_services(group)
        codes, names, durations, minutes = group.values_at("items", "names", "durations", "minutes")
        raise InvalidScope unless codes.is_a?(Array) && codes.any? && codes.uniq == codes &&
          names.is_a?(Hash) && durations.is_a?(Hash) && (minutes.nil? || scope_count?(minutes))
        services = codes.map do |code|
          raise InvalidScope unless scope_name?(code) && scope_name?(names[code]) && scope_count?(durations[code]) &&
            (minutes.nil? || durations[code] == minutes)
          { name: names[code], duration_minutes: durations[code] }
        end
        { duration_minutes: minutes, services: services }
      end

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
