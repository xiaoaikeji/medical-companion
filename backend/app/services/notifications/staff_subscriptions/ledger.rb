module Notifications
  module StaffSubscriptions
    # Called with the original user locked. Only server-verified grants
    # qualify. The notification holds the delivery result, not this ledger.
    class Ledger
      def initialize(user, identity, template_id, kind)
        @user, @identity, @template_id, @kind = user, identity, template_id, kind
        @owner = AppConfiguration.new(identity.app).digest([ user.id, identity.id, identity.appid, identity.openid, template_id, kind ])
        @signer = Rails.application.message_verifier("staff-subscription-receipts")
        data = user.login_profile.dig("subscriptions", identity.id.to_s, template_id)
        @grants = {}
        return if data.nil?
        raise Unavailable unless data.is_a?(Hash) && data.keys.sort == %w[active grants remaining] && data["grants"].is_a?(Array)
        data.fetch("grants").each do |stamp|
          entry = @signer.verified(stamp, purpose: @owner) if stamp.is_a?(String)
          raise Unavailable unless entry.is_a?(Array) && entry.size == 2 && !@grants.key?(entry.first)
          raise Unavailable unless entry.last.is_a?(Hash) && entry.last["at"].is_a?(String)
          @grants[entry.first] = entry.last
        end
        raise Unavailable unless data.slice("active", "remaining") == counters
      rescue TypeError, ArgumentError, ActiveSupport::MessageVerifier::InvalidSignature
        raise Unavailable
      end

      # A new, empty ledger is usable for recording but proves no prior
      # authorization. Reading historical evidence never calls the channel.
      def verified_history?
        period = [ @user.created_at, @identity.created_at ].max..Time.current
        reservations = Set.new
        @grants.any? && @grants.all? do |key, row|
          next false unless key.is_a?(String) && key.match?(/\A[0-9a-f]{64}\z/) &&
            row["decision"].in?(%w[accept decline revoke]) && period.cover?(Time.iso8601(row.fetch("at")))
          next true if row.keys.sort == %w[at decision]

          row.keys.sort == %w[at decision held_by] && @kind == "once" && row["decision"] == "accept" &&
            row["held_by"].is_a?(Integer) && row["held_by"].positive? && reservations.add?(row["held_by"])
        end
      end

      def record!(grant)
        key = Digest::SHA256.hexdigest(grant.event_id)
        at = grant.time.iso8601(6)
        decision = { "at" => at, "decision" => grant.decision }
        if (previous = @grants[key])
          raise Unavailable unless previous.slice("at", "decision") == decision
          return :duplicate
        end
        @grants[key] = decision
        save!
        :recorded
      end

      def available(period)
        eligible.find { |_, row| !row.key?("held_by") && period.cover?(Time.iso8601(row.fetch("at"))) }&.first
      end

      def reserve!(key, notification)
        return if @kind == "long"
        raise Unavailable unless eligible[key] && !@grants[key].key?("held_by")
        @grants[key]["held_by"] = notification.id
        save!
      end

      def held?(key, notification, period)
        row = eligible[key]
        row && period.cover?(Time.iso8601(row.fetch("at"))) && (@kind == "long" || row["held_by"] == notification.id)
      end

      def release!(key, notification)
        return unless @kind == "once" && @grants[key] && @grants[key]["held_by"] == notification.id
        @grants[key].delete("held_by")
        save!
      end

      private

      def eligible
        revoked = @grants.values.filter_map { |item| Time.iso8601(item.fetch("at")) unless item["decision"] == "accept" }.max
        @grants.select do |_, row|
          row["decision"] == "accept" && (!revoked || Time.iso8601(row.fetch("at")) > revoked)
        end.sort_by { |key, row| [ Time.iso8601(row.fetch("at")), key ] }.to_h
      end

      def counters
        { "active" => @kind == "long" && eligible.any?,
          "remaining" => @kind == "once" ? eligible.count { |_, row| !row.key?("held_by") } : 0 }
      end

      def save!
        # The account-closure contract allows exactly active/remaining/grants.
        # Authenticate the binding, original owner and hold in each receipt.
        stamps = @grants.map { |key, row| @signer.generate([ key, row ], purpose: @owner) }
        profile = @user.login_profile.deep_dup
        profile["subscriptions"] ||= {}
        profile["subscriptions"][@identity.id.to_s] ||= {}
        profile["subscriptions"][@identity.id.to_s][@template_id] = counters.merge("grants" => stamps)
        @user.update!(login_profile: profile)
      end
    end
  end
end
