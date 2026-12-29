module Api
  module MiniProgram
    class MembershipBenefitsController < BaseController
      include BenefitScope
      wrap_parameters false

      def index
        return head :not_found unless Memberships.policy == PeizhenMemberships && Catalog.source == PeizhenCatalog && Catalog.policy == PeizhenCatalog
        read_scope("area_id", "before_id") do |query|
          id = scope_id!(query["area_id"])
          cursor = scope_id!(query["before_id"]) if query.key?("before_id")
          area = Area.opened.lock("FOR SHARE NOWAIT").find_by(id: id) || raise(UnavailableArea)
          benefits(area, cursor)
        end
      end

      private

      def benefits(area, cursor)
        account = Memberships::Account.read(@user)
        current = account.current
        raise InvalidScope unless current.is_a?(Hash) && scope_name?(current["level"])
        level = account.rules.level(current["level"])
        raise InvalidScope unless scope_name?(level["name"])
        terms = discount(level)
        exceptions = level.fetch("overrides", {})
        selected = level.fetch("services", [])
        raise InvalidScope unless selected.is_a?(Array) && exceptions.is_a?(Hash)
        (selected + exceptions.keys).each { |code| Memberships.number!(code) }
        overrides = exceptions.transform_values { |item| item == "off" ? nil : discount(item) }

        catalog = Directory::ServiceCatalog.new(area, cover_url: nil)
        rows = catalog.offerings.order(id: :desc)
        rows = rows.where("services.id < ?", cursor) if cursor
        if !terms || selected.any?
          codes = terms ? selected : []
          rows = rows.where(code: codes | overrides.keys)
        end
        rows = rows.where.not(code: overrides.select { |_, rule| rule.nil? }.keys)
        limit = AccountPagination::PAGE_SIZE
        page = rows.limit(limit + 1).pluck(:id, :name, :code)
        items = page.first(limit).map do |id, name, code|
          rule = overrides.fetch(code, terms)
          raise InvalidScope unless scope_count?(id) && scope_name?(name) && rule
          # Use the same threshold and reduction as the order's policy, without
          # implying that an individual order has met its minimum spend.
          minimum = rule[:minimum]
          raise InvalidScope unless account.rules.benefit(level["code"], code, minimum) == rule[:discount] &&
            account.rules.benefit(level["code"], code, minimum - 1).zero?
          rule.merge(id: id, name: name)
        end
        base = terms || { minimum: nil, discount: nil }
        { area_id: area.id, level: base.merge(name: level["name"]), items: items,
          next_before_id: (items.last[:id] if page.size > limit) }
      end

      def discount(item)
        raise InvalidScope unless item.is_a?(Hash)
        minimum, reduction = item.values_at("minimum", "discount")
        return if minimum.nil? && reduction.nil?
        raise InvalidScope unless scope_count?(minimum) && scope_count?(reduction) && reduction <= minimum && minimum <= 9_999_999_999
        { minimum: minimum, discount: reduction }
      end
    end
  end
end
