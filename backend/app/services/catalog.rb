module Catalog
  class Error < StandardError; end
  class Denied < Error; end
  Item = Data.define(:id, :name, :category_id, :active)

  class << self
    attr_accessor :policy, :source

    def kinds = policy ? policy.kinds : {}
    def positions(kind) = policy.respond_to?(:positions) ? policy.positions(kind) : []
    def referenced?(row) = source && source.kind == row.kind && source.referenced?(row.id) != false

    def archive_reason!(value, was_archived:, archived:)
      return if was_archived == archived

      reason = value.to_s.strip
      raise Error, "请填写#{archived ? '归档' : '恢复'}原因，最多 300 字" unless reason.size.between?(1, 300)

      reason
    end

    def access(admin, kind, scope = Admins::UserAccess.new(admin))
      return [] unless admin.enabled? && kinds.key?(kind)

      Array(policy.permissions(admin, scope, kind))
    end

    def log_scope(admin, scope)
      rows = Log.where(category: "catalog", source: "admin", actor_type: "Admin", target_type: "Category", action: "category.save")
      services = Log.none
      if access(admin, "service", scope).include?(:manage)
        services = Log.where(category: "catalog", source: "admin", actor_type: "Admin", target_type: "Service", action: "service.save")
        services = services.or(Log.where(category: "catalog", source: "admin", actor_type: "Admin", target_type: "Skill", action: "skill.save"))
        services = services.where(actor_id: admin.id) unless scope.global_admin?
      end
      kinds.keys.reduce(services) do |result, kind|
        rights = access(admin, kind, scope)
        next result unless rights.include?(:read) && rights.intersect?(%i[own_logs all_logs])

        part = rows.where(target_id: Category.where(kind: kind).select(:id))
        result.or(rights.include?(:all_logs) ? part : part.where(actor_id: admin.id))
      end
    end

    def tree(kind, admin: nil)
      raise Denied unless kinds.key?(kind)
      raise Denied if admin && !access(admin, kind).intersect?(%i[read select])

      Tree.new(Category.where(kind: kind).order(:sort_order, :id).to_a)
    end

    def options(admin: nil)
      raise Error, "项目目录未接入" unless source
      raise Denied if admin && !source.allowed?(admin, Admins::UserAccess.new(admin))

      Options.new(source, admin)
    end

    def points_rule(default, overrides, id)
      raise Error, "无效项目" unless options.items.key?(id)

      overrides.fetch(id, default)
    end
  end

  class Tree
    attr_reader :rows

    def initialize(records)
      @map = records.index_by(&:id)
      @children = records.group_by(&:parent_id)
      @rows = descendants(nil)
      raise Error, "分类路径异常" if rows.size != records.size
    end

    def descendants(id)
      stack = @children.fetch(id, []).reverse
      result = []
      until stack.empty?
        row = stack.pop
        result << row
        stack.concat(@children.fetch(row.id, []).reverse)
      end
      result
    end

    def ancestors(id)
      result = []
      while id
        row = @map.fetch(id) { raise Error, "请核对分类用途和路径" }
        result.unshift(row)
        id = row.parent_id
      end
      result
    end

    def path(id) = ancestors(id).map(&:name).join(" / ")

    def options
      rows.select(&:active?).map { |row| [ "#{path(row.id)} · ##{row.id}", row.id ] }
    end
  end

  class Options
    attr_reader :tree, :items, :label

    def initialize(source, admin)
      @label = source.label
      @tree = Catalog.tree(source.kind, admin: admin) if source.kind
      @items = {}
      source.items(admin).each do |item|
        next unless item.active == true
        raise Error, "请核对项目编号" unless item.id.is_a?(String) && item.id.match?(/\A[a-zA-Z0-9_.-]{1,100}\z/)
        if tree
          raise Error, "每个项目须指定一个主分类" unless item.category_id.is_a?(Integer)
          next unless tree.ancestors(item.category_id).all?(&:active?)
        end
        raise Error, "同一编号对应不同项目" if items.key?(item.id) && items[item.id] != item

        items[item.id] = item
      end
    end

    def search(query: "", category_id: nil)
      raise Error, "分类不可用" if category_id && (!tree || tree.ancestors(category_id).any? { |row| !row.active? })

      items.values.select do |item|
        (!category_id || tree.ancestors(item.category_id).any? { |row| row.id == category_id }) &&
          "#{item.name} #{item.id}".downcase.include?(query.downcase)
      end
    end

    def verify!(ids)
      unless ids.is_a?(Array) && ids.present? && (ids - items.keys).empty?
        raise Error, "请选择授权内的有效项目，旧编号无法匹配时请先完成映射"
      end
      ids.uniq
    end
  end
end
