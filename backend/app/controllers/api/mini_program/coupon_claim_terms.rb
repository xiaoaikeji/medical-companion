module Api
  module MiniProgram
    # Build only the public view of a currently issuable offer. The snapshot
    # stays server-side for comparison with the result of Coupons.issue!.
    class CouponClaimTerms
      Preview = Data.define(:id, :payload, :snapshot)
      Invalid = CouponsController::InvalidCoupon

      def initialize(user)
        @user = user
      end

      def preview!(offer, now, version: nil)
        raise Invalid unless offer.terms.is_a?(Hash) && valid_integer?(offer.id, 1) && valid_integer?(offer.lock_version)
        terms = offer.snapshot
        channels = terms.fetch("channels", %w[admin claim])
        raise Marketing::Denied unless offer.enabled? && channels.is_a?(Array) && channels.include?("claim")
        raise Marketing::Error, "活动已更新，请刷新后重新确认" if version && version != offer.lock_version

        PeizhenCoupons.check!(terms, "claim", now)
        offer.check_capacity!(@user)
        raise Invalid unless terms["name"].is_a?(String) && terms["name"].present? && valid_integer?(terms["discount"], 1) &&
          valid_integer?(terms["minimum"]) && [ true, false ].include?(terms["points"])

        first, last = period!(terms, now)
        names = scope_names!(terms)
        payload = { id: offer.id, version: offer.lock_version, name: offer.name, minimum: terms["minimum"], discount: terms["discount"],
          points: terms["points"], scope: terms["scope"], scope_names: names, days: terms["days"],
          claim_from: timestamp(terms["claim_from"]), claim_until: timestamp(terms["claim_until"]),
          starts_at: first.utc.iso8601(3), expires_at: last.utc.iso8601(3) }
        raise Invalid unless payload[:expires_at] > payload[:starts_at]
        Preview.new(offer.id, payload, terms)
      end

      private

      def valid_integer?(value, minimum = 0)
        value.is_a?(Integer) && value.between?(minimum, AccountPagination::MAX_SAFE_INTEGER)
      end

      def timestamp(value)
        Time.iso8601(value).utc.iso8601(3) unless value.nil?
      end

      def period!(terms, now)
        if terms.key?("days")
          days = terms["days"]
          raise Invalid unless days.is_a?(Integer) && days.between?(1, 99_999) && !terms["start"] && !terms["end"]
          [ now, now + days.days ]
        else
          first = Time.iso8601(terms.fetch("start"))
          last = Time.iso8601(terms.fetch("end"))
          raise Marketing::Error, "活动已到期" if last <= now
          [ first, last ]
        end
      end

      def scope_names!(terms)
        return plan_names!(terms["plans"]) if terms["scope"] == "plans"

        catalog = @catalog ||= Catalog.options
        codes = case terms["scope"]
        when "all"
          catalog.items.keys
        when "category"
          raise Invalid unless Catalog.source&.kind == terms["kind"] && Catalog.policy && valid_integer?(terms["category_id"], 1)
          catalog.search(category_id: terms["category_id"]).map(&:id)
        when "items"
          terms["items"]
        else
          raise Invalid
        end
        terms["items"] = catalog.verify!(codes)
        @names ||= Service.for_sale.where(code: catalog.items.keys).pluck(:code, :name).to_h
        terms["names"] = @names.slice(*terms["items"])
        raise Invalid unless terms["names"].size == terms["items"].size
        terms["scope"] == "all" ? [] : terms["names"].values
      end

      def plan_names!(ids)
        raise Invalid unless Marketing.plans && ids.is_a?(Array) && ids.any? && ids.all? { |id| valid_integer?(id, 1) }
        names = MarketingOffer.where(id: ids, kind: "plan", enabled: true).pluck(:id, :name).to_h
        raise Invalid unless names.size == ids.size
        names.values_at(*ids)
      end
    end
  end
end
