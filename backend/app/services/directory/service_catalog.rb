module Directory
  # Public, new-sale information only. Existing passes are checked in the redemption flow.
  class ServiceCatalog
    PAGE_SIZE = 20
    FEE_NOTICE = "平台只收约定的服务费和已确认的加时费。挂号、检查、药品、停车等费用请直接付给收费方，平台和服务人员不垫付。".freeze

    def initialize(area, cover_url:)
      @cover_url = cover_url
      days = Directory.booking.settings["max_days"]
      @context = { area_id: area.id, max_days: (days if days.is_a?(Integer) && days.positive?) }
      @categories = []
      @roots = {}
      # The shared tree is already in display order with parents before children.
      Catalog.tree("service").rows.each do |node|
        next unless node.active?
        if node.parent_id
          @roots[node.id] = @roots.fetch(node.parent_id) if @roots.key?(node.parent_id)
        else
          @roots[node.id] = node.id
          @categories << { id: node.id, name: node.name, on_homepage: node.position == "首页" }
        end
      end
    end

    def category?(id) = id.present? && @roots[id] == id

    def list(category_id, page)
      rows = services
      rows = rows.where(category_id: @roots.select { |_, root| root == category_id }.keys) if category_id
      items = rows.order(:sort, :id).offset((page - 1) * PAGE_SIZE).limit(PAGE_SIZE + 1).to_a
      @context.merge(category_id: category_id, categories: @categories, page: page,
        has_more: items.size > PAGE_SIZE, items: items.first(PAGE_SIZE).map { |row| summary(row) })
    end

    # The configured target may be outside the first page or the homepage categories.
    def available?(id) = services.exists?(id: id)

    # Buyer directories share the new-sale rules, without loading any attachments.
    def offerings = services.except(:preload)

    def self.selection(service)
      { id: service.id, name: service.name, price_cents: service.price, duration_minutes: service.duration,
        location_type: service.location_type, advance_minutes: service.rules.fetch("advance_booking", 0), version: service.lock_version }
    end

    def detail(id)
      row = services.find_by(id: id)
      return unless row

      item = summary(row).merge(requires_presence: row.rules["requires_presence"],
        steps: text(row, "steps"), notice: text(row, "notice"), included: text(row, "included"),
        excluded: text(row, "excluded"), fee_notice: FEE_NOTICE, overtime: overtime(row))
      @context.merge(item: item)
    end

    def cover(id)
      services.find_by(id: id)&.image_attachment&.blob
    end

    private

    # Match Service#bookable! before pagination without loading each service's skills.
    # Every required group needs at least one enabled alternative.
    def services
      unusable = ServiceSkill.left_joins(:skill).group(:service_id, :group_no)
        .having("COUNT(*) FILTER (WHERE skills.enabled) = 0").select(:service_id)
      scope = Service.for_sale.where(category_id: @roots.keys).where("duration > 0")
        .where("jsonb_typeof(rules->'requires_presence') = 'boolean'")
        .where("rules->'sale_closed' IS NULL OR rules @> ?", { sale_closed: false }.to_json)
        .where("rules->'advance_booking' IS NULL OR (jsonb_typeof(rules->'advance_booking') = 'number' AND rules->>'advance_booking' ~ '^[0-9]+$')")
      exempt = scope.where("rules @> ?", { no_skill_required: true }.to_json)
        .where.not(id: ServiceSkill.select(:service_id))
      required = scope.where("rules->'no_skill_required' IS NULL OR rules @> ?", { no_skill_required: false }.to_json)
        .where(id: ServiceSkill.select(:service_id)).where.not(id: unusable)
      exempt.or(required).preload(image_attachment: :blob)
    end

    def summary(row)
      details = row.details
      { id: row.id, category_id: @roots.fetch(row.category_id), name: row.name,
        cover_url: (@cover_url.call(row.id, row.image.blob) if row.image.attached?),
        price_cents: row.price, original_price_cents: row.original_price, duration_minutes: row.duration,
        advance_minutes: row.rules.fetch("advance_booking", 0), location_type: row.location_type,
        on_homepage: details.is_a?(Hash) && details["homepage"].is_a?(Hash) && details["homepage"]["position"] == "首页",
        recommend: row.recommend?, intro: text(row, "intro"), tags: text(row, "tags"), version: row.lock_version }
    end

    def text(row, key)
      return unless row.details.is_a?(Hash)

      value = row.details[key]
      value.presence if value.is_a?(String)
    end

    def overtime(row)
      terms = row.rules["overtime"]
      return unless terms.is_a?(Hash) && terms.values_at("unit_minutes", "unit_cents").all? { |n| n.is_a?(Integer) && n.positive? }

      terms.slice("unit_minutes", "unit_cents")
    end
  end
end
