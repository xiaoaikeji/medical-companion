module Memberships
  class Rules
    attr_reader :data, :levels, :version

    def self.current(lock: false)
      raise Denied unless Memberships.enabled?

      row = Setting.lock(lock ? "FOR SHARE" : false).find_by(key: "membership")
      new(row&.settings || {})
    end

    def initialize(data)
      @data = { "version" => 0, "basis" => Memberships.policy.default_basis, "mode" => "difference", "levels" => [] }.merge(data)
      raw = @data.fetch("levels")
      unless raw.is_a?(Array) && raw.all? { |level| level.is_a?(Hash) && level["rank"].is_a?(Integer) }
        raise Error, "请为每个等级填写顺序"
      end
      # Existing definitions predate list IDs. Assign them in their stored order once.
      raw.each_with_index { |item, index| item["list_id"] ||= index + 1 }
      @levels = raw.sort_by { |level| level["rank"] }
      @version = @data.fetch("version")
    end

    def basic
      { "code" => "basic", "rank" => 0, "name" => Memberships.policy.basic_name, "enabled" => true }
    end

    def level(code)
      return basic if code == "basic"

      levels.find { |item| item["code"] == code } || raise(Conflict, "等级不存在，请刷新后核对")
    end

    def basis = data["basis"]
    def mode = data["mode"]
    def automatic = levels.select { |item| item["enabled"] && item["auto"] }
    def eligible(progress) = automatic.reverse.find { |item| progress[basis] >= item[basis] } || basic

    def validate!(prior)
      raise Error, "请核对升级依据和计价方式" unless basis.in?(%w[count amount]) && mode.in?(%w[difference full])
      if (prior.levels.pluck("code") - levels.pluck("code")).any?
        raise Error, "已有等级只能停用，不能删除"
      end
      %w[rank code name plan].each do |key|
        values = levels.pluck(key).compact
        raise Error, "等级名称、顺序、编号或方案重复" unless values.uniq.size == values.size
      end
      levels.each do |item|
        Memberships.number!(item["code"])
        raise Error, "请核对等级开关" unless [ item["enabled"], item["auto"] ].all? { |flag| [ true, false ].include?(flag) }
        raise Error, "请核对项目范围" unless item.fetch("services", []).is_a?(Array) && item.fetch("overrides", {}).is_a?(Hash)
        raise Error, "请核对等级名称和顺序" if item["code"] == "basic" || !positive?(item["rank"]) ||
          !item["name"].is_a?(String) || !item["name"].strip.size.between?(1, 40) || item["name"] == basic["name"]
        raise Error, "启用等级时，请至少打开自动升级或付费升级中的一项" if item["enabled"] && !item["auto"] && !item["plan"]
        if item["plan"]
          Memberships.number!(item["plan"])
          raise Error, "购买价格须大于 0 元" unless positive?(item["price"])
        elsif item["price"]
          raise Error, "请开启付费升级后再设置购买价格"
        end
        validate_discount!(item)
        item.fetch("overrides", {}).each do |id, rule|
          Memberships.number!(id)
          validate_discount!(rule) unless rule == "off"
        end
      end
      thresholds = automatic.pluck(basis)
      unless thresholds.all? { |n| positive?(n) } && thresholds.each_cons(2).all? { |a, b| a < b }
        raise Error, "请检查所有启用的自动升级等级，#{basis == 'count' ? '次数' : '消费'}门槛须大于零，等级越高，门槛也要越高"
      end
    end

    def benefit(code, service, subtotal)
      item = level(code)
      rule = item.fetch("overrides", {})[service]
      return 0 if rule == "off"
      return 0 if !rule && item["services"].present? && !item["services"].include?(service)

      rule ||= item
      subtotal >= rule.fetch("minimum", 0) ? [ subtotal, rule.fetch("discount", 0) ].min : 0
    end

    def history
      data.deep_transform_keys { |key| { "code" => "identifier", "name" => "title" }.fetch(key, key) }
    end

    def self.publish!(actor:, version:, basis:, mode:, levels:, reason: nil, change: nil, confirmation: nil)
      ApplicationRecord.transaction(requires_new: true) do
        admin = Memberships.authorize!(actor, change ? :manage_levels : :configure)
        Memberships.authorize!(actor, :levels) if change
        Setting.insert_all([ { key: "membership" } ], unique_by: :key) unless Setting.exists?(key: "membership")
        row = Setting.lock.find_by!(key: "membership")
        prior = new(row.settings)
        raise Conflict, "配置已更新，请刷新核对" unless version == prior.version

        if change && Catalog.source
          Category.synchronize!(shared: true)
          begin
            options = Catalog.options(admin: admin)
            id = change.fetch("identifier")
            [ prior.levels, levels ].each do |list|
              item = list.find { |l| l["code"] == id }
              next unless item

              ids = Array(item["services"]) + item.fetch("overrides", {}).keys
              options.verify!(ids) if ids.any?
            end
          rescue Catalog::Denied
            raise Denied
          rescue Catalog::Error => error
            raise Error, error.message
          end
        end
        if change
          raise Denied unless prior.basis == basis && prior.mode == mode
        elsif levels != prior.levels
          Memberships.authorize!(actor, :manage_levels)
        end

        ids = prior.levels.to_h { |item| [ item["code"], item["list_id"] ] }
        last_id = ids.values.max || 0
        raise Error, "请核对等级信息" unless levels.is_a?(Array)

        levels = levels.map do |item|
          raise Error, "请核对等级信息" unless item.is_a?(Hash)

          item.merge("list_id" => ids.fetch(item["code"]) { last_id += 1 })
        end
        rules = new("version" => version + 1, "basis" => basis, "mode" => mode, "levels" => levels)
        rules.validate!(prior)
        row.update!(settings: rules.data)
        subsidy = PeizhenForecast.check!(row, admin, confirmation, reason: reason) if prior.levels != rules.levels && change&.dig("operation") != "停用"
        Log.record!(actor: admin, category: "membership", action: "membership.configure", target: row,
          details: { version: rules.version, reason: subsidy&.dig(:reason), before: prior.history, after: rules.history,
            level_change: change, subsidy: subsidy, effective_at: Time.current.iso8601(6) }.compact)
        User.where(id: MembershipRecord.select(:user_id)).find_each do |user|
          Account.write(user) { |account| account.promote!("publish:#{rules.version}:#{user.id}") }
        end
        rules
      end
    end

    private

    def positive?(value) = value.is_a?(Integer) && value.between?(1, 9_999_999_999)

    def validate_discount!(item)
      return if item["minimum"].nil? && item["discount"].nil?

      unless positive?(item["minimum"]) && positive?(item["discount"]) && item["discount"] <= item["minimum"]
        raise Error, "优惠门槛与减免须大于零，减免不能超过门槛"
      end
    end
  end
end
