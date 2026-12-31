class MiniProgramPresentation
  include ActiveModel::Model

  APPEARANCES = %w[A B C].freeze
  Tab = Data.define(:url, :label, :link_type, :sort_order, :default_enabled)
  TABS = {
    "home" => Tab.new("/pages/index/index", "首页", "tab", 0, true),
    "service" => Tab.new("/pages/service/index", "服务", "page", 5, false),
    "order" => Tab.new("/pages/orders/index", "订单", "page", 10, false),
    "feedback" => Tab.new("/pages/ucenter/feedback", "意见反馈", "page", 15, false),
    "profile" => Tab.new("/pages/ucenter/index", "我的", "tab", 20, true)
  }.freeze
  MAX_LABEL = 12
  # 留出右侧定稿插画的宽度，窄屏也保留两行标题和一行按钮。
  BANNER_TEXT = { "line_one" => [ "第一行标题", 11 ], "line_two" => [ "第二行标题", 11 ],
    "button" => [ "按钮文字", 12 ] }.freeze
  BANNER_FIELDS = [ :enabled, :service_id, *BANNER_TEXT.keys.map(&:to_sym) ].freeze
  SERVICE_SHORTCUTS = { "care" => "护理服务", "agency" => "代办服务", "family" => "长者陪伴" }.freeze
  # B 原图位的标题可用宽度为 386rpx，字号 39rpx。
  SECOND_BANNER_TEXT = { "line_one" => [ "第一行标题", 9 ], "line_two" => [ "第二行标题", 9 ] }.freeze
  SECOND_SHORTCUTS = { "half_day_service_id" => "半天陪诊", "agency" => "代办服务", "care" => "护理服务" }.freeze
  # 各外观共用一套首页配置；旧字段只在首次统一保存前读取，之后仅留作历史恢复。
  HOME_SHORTCUTS = { "half_day_service_id" => "半天陪诊", "agency" => "代办服务", "care" => "护理服务", "family" => "长者陪伴" }.freeze
  # 原 B 横幅没有按钮文字，合并时补一个。
  DEFAULT_BUTTON = "查看详情"
  attr_accessor :appearance, :tabs, :service_banner, :service_shortcuts, :second_banner, :second_shortcuts,
    :home_promo, :home_shortcuts, :home_saved

  def self.shortcut_categories
    Category.where(kind: "service", parent_id: nil, state: "active")
  end

  def self.for(app)
    stored = app.page_presentation
    saved_tabs = stored.fetch("tabs", {})
    rows = TABS.to_h do |key, tab|
      row = saved_tabs.fetch(key) do
        { "label" => tab.label, "enabled" => tab.default_enabled, "sort_order" => tab.sort_order }
      end
      [ key, row ]
    end
    home_saved = stored.key?("home_promo") || stored.key?("home_shortcuts")
    home_promo, home_shortcuts = home_saved ? stored.values_at("home_promo", "home_shortcuts") : legacy_home(stored)
    new(appearance: stored.fetch("appearance", "A"), tabs: rows, home_saved: home_saved,
      home_promo: home_promo.is_a?(Hash) ? home_promo : {},
      home_shortcuts: home_shortcuts.is_a?(Hash) ? home_shortcuts : {},
      service_banner: stored["service_banner"].is_a?(Hash) ? stored["service_banner"] : {},
      service_shortcuts: stored["service_shortcuts"].is_a?(Hash) ? stored["service_shortcuts"] : {},
      second_banner: stored["second_banner"].is_a?(Hash) ? stored["second_banner"] : {},
      second_shortcuts: stored["second_shortcuts"].is_a?(Hash) ? stored["second_shortcuts"] : {})
  end

  # 尚无通用配置时，按原来启用的外观读取旧绑定。这里只读，首次修改保存时才写入。
  def self.legacy_home(stored)
    appearance = stored.fetch("appearance", "A")
    groups = [ [ "service_banner", "service_shortcuts", SERVICE_SHORTCUTS.keys ],
      [ "second_banner", "second_shortcuts", SECOND_SHORTCUTS.keys ] ]
    groups.reverse! if appearance == "B"
    [ legacy_promo(stored, groups.map(&:first), appearance), legacy_shortcuts(stored, groups, appearance) ]
  end

  def self.legacy_promo(stored, keys, appearance)
    keys = keys.select { |key| stored[key].is_a?(Hash) && stored[key].present? }
    # 外观 C 没有自己的绑定，优先取仍启用的一组；其它外观保留原启用状态。
    source = (keys.find { |key| stored[key]["enabled"] == true } if appearance == "C") || keys.first
    return {} unless source

    row = stored[source]
    promo = BANNER_TEXT.keys.to_h { |key| [ key, row.fetch(key, "") ] }
      .merge("enabled" => row["enabled"] == true, "service_id" => Directory.id(row["service_id"]))
    promo["button"] = DEFAULT_BUTTON if source == "second_banner"
    promo
  end

  def self.legacy_shortcuts(stored, groups, appearance)
    decided = []
    groups.each_with_object({}) do |(_, key, slots), result|
      row = stored[key]
      next unless row.is_a?(Hash) && row.present?

      result.merge!(row.slice(*(slots - decided)))
      # 原启用外观中空着的入口视为已隐藏；外观 C 只按实际绑定合并。
      decided |= appearance == "C" ? row.keys & slots : slots
    end
  end
  private_class_method :legacy_promo, :legacy_shortcuts

  # 旧表单没有横幅字段。关闭时保留原内容，不能把缺失的开关解释为关闭。
  def edit_banner(input, second: false)
    replace_banner(second ? :second_banner : :service_banner, input, second ? SECOND_BANNER_TEXT : BANNER_TEXT)
  end

  def edit_home_promo(input)
    replace_banner(:home_promo, input, BANNER_TEXT)
  end

  def public_service_banner
    row = home_saved ? home_promo : service_banner
    return unless appearance == "A" && row.is_a?(Hash) && row["enabled"] == true
    return if home_saved && !row["service_id"].is_a?(Integer)
    return unless (id = Directory.id(row["service_id"])) && BANNER_TEXT.all? { |key, (_, limit)| banner_text?(row[key], limit) }

    { service_id: id, line_one: row["line_one"], line_two: row["line_two"], button: row["button"] }
  end

  # B 单独绑定半天陪诊项目，不能从横幅、时长或项目名称推定。
  def public_second_home(catalog)
    return {} unless appearance == "B"

    result = {}
    # 旧版 B 最多显示九个字，超长时不发布旧版横幅，也不回退到历史项目。
    row = (home_saved ? home_promo : second_banner).to_h
    id = row["service_id"]
    if row["enabled"] == true && id.is_a?(Integer) && Directory.id(id) &&
        SECOND_BANNER_TEXT.all? { |key, (_, limit)| banner_text?(row[key], limit) } && catalog.available?(id)
      result[:second_banner] = row.slice("service_id", "line_one", "line_two")
    end
    entries = (home_saved ? home_shortcuts : second_shortcuts).to_h.select do |key, target|
      next false unless target.is_a?(Integer) && Directory.id(target) && SECOND_SHORTCUTS.key?(key)

      key == "half_day_service_id" ? catalog.available?(target) : catalog.category?(target)
    end
    result[:second_shortcuts] = entries if entries.present?
    result
  end

  # 只替换本次表单明确提交的入口。留空单独关闭，不继承其它应用或首页分类。
  def edit_shortcuts(input, second: false)
    fields = second ? SECOND_SHORTCUTS : SERVICE_SHORTCUTS
    entries = replace_shortcuts(second ? second_shortcuts : service_shortcuts, input, fields) { :base }
    if second
      self.second_shortcuts = entries
    else
      self.service_shortcuts = entries
    end
  end

  def edit_home_shortcuts(input)
    self.home_shortcuts = replace_shortcuts(home_shortcuts, input, HOME_SHORTCUTS) { |key| :"home_#{key}" }
  end

  # 首次保存前，通用配置沿用本次修改后的旧绑定，且仍按修改前的外观选择。
  def inherit_home(previous_appearance)
    return if home_saved

    self.home_promo, self.home_shortcuts = self.class.legacy_home(legacy_settings.merge("appearance" => previous_appearance))
  end

  # home_shortcuts 即使为空也返回，让新客户端知道已有通用配置，不再回退到旧字段。
  def public_home(catalog)
    return {} unless home_configured?

    shortcuts = home_shortcuts.to_h.slice(*HOME_SHORTCUTS.keys).select do |key, id|
      next false unless id.is_a?(Integer) && Directory.id(id)

      key == "half_day_service_id" ? catalog.available?(id) : catalog.category?(id)
    end
    result = { home_shortcuts: shortcuts }
    row = home_promo.to_h
    id = row["service_id"]
    if row["enabled"] == true && id.is_a?(Integer) && Directory.id(id) &&
        BANNER_TEXT.all? { |key, (_, limit)| banner_text?(row[key], limit) } && catalog.available?(id)
      result[:home_promo] = { service_id: id, line_one: row["line_one"], line_two: row["line_two"], button: row["button"] }
    end
    result
  end

  def public_service_shortcuts(catalog)
    return {} unless appearance == "A"

    entries = home_saved ? home_shortcuts : service_shortcuts
    entries.to_h.slice(*SERVICE_SHORTCUTS.keys).select { |_, id| id.is_a?(Integer) && catalog.category?(id) }
  end

  validate :validate_shortcuts, if: -> { @changed_shortcuts.present? }
  validate do
    @submitted_banners&.each do |name, (input, previous, banner, fields)|
      validate_banner(input, previous, banner, fields, common: name == :home_promo)
    end
  end
  validate do
    errors.add(:base, "请选择有效的外观") unless APPEARANCES.include?(appearance)
    unless tabs.is_a?(Hash) && tabs.keys.sort == TABS.keys.sort
      errors.add(:base, "请填写完整的底部导航")
      next
    end
    TABS.each do |key, tab|
      row = tabs[key]
      unless row.is_a?(Hash) && [ true, false, "1", "0" ].include?(row["enabled"]) &&
          row["label"].is_a?(String) && row["label"].strip.length.in?(1..MAX_LABEL) &&
          row["sort_order"].to_s.match?(/\A\d{1,3}\z/)
        errors.add(:base, "#{tab.label}的名称须为 1 至 #{MAX_LABEL} 个字符，排序须为 0 至 999 的整数")
      end
    end
    errors.add(:base, "请至少显示一个底部导航入口") if errors.empty? && TABS.keys.none? { |key| enabled?(key) }
  end

  def enabled?(key) = [ true, "1" ].include?(tabs&.dig(key, "enabled"))

  def settings
    rows = tabs.to_h do |key, row|
      [ key, { "label" => row.fetch("label").strip, "sort_order" => row.fetch("sort_order").to_i, "enabled" => enabled?(key) } ]
    end
    result = { "appearance" => appearance, "tabs" => rows }.merge(legacy_settings)
    result.merge!("home_promo" => home_promo.to_h, "home_shortcuts" => home_shortcuts.to_h) if home_configured?
    result
  end

  def public_values
    visible = TABS.keys.select { |key| enabled?(key) }
    ordered = visible.sort_by { |key| [ tabs.fetch(key).fetch("sort_order"), TABS.keys.index(key) ] }
    tab_bar = ordered.map do |key|
      tab = TABS.fetch(key)
      { label: tabs.fetch(key).fetch("label"), url: tab.url, link_type: tab.link_type, icon: key }
    end
    { appearance: appearance, tab_bar: tab_bar }
  end

  private

  def legacy_settings
    { "service_banner" => service_banner, "service_shortcuts" => service_shortcuts,
      "second_banner" => second_banner, "second_shortcuts" => second_shortcuts }.select { |_, value| value.present? }
  end

  def home_configured?
    home_saved || home_promo.present? || home_shortcuts.present? || legacy_settings.present?
  end

  def replace_banner(name, input, fields)
    previous = public_send(name) || {}
    row = input["enabled"] == "0" ? previous.merge(input) : input
    banner = fields.keys.to_h { |key| [ key, row[key].to_s ] }.merge(
      "enabled" => input["enabled"] == "1", "service_id" => Directory.id(row["service_id"]))
    banner = {} if !banner["enabled"] && banner["service_id"].nil? && fields.keys.all? { |key| banner[key].blank? }
    public_send("#{name}=", banner)
    (@submitted_banners ||= {})[name] = [ input, previous, banner, fields ]
  end

  # 旧表单字段已不在页面上，错误归到 :base；通用字段在原位置提示。
  def replace_shortcuts(current, input, fields)
    entries = current.to_h.dup
    input.slice(*fields.keys).each do |key, raw|
      if raw == "" || raw == "off"
        entries.delete(key)
        next
      end
      id = Directory.id(raw)
      next if id && entries[key] == id

      entries[key] = id
      (@changed_shortcuts ||= []) << [ yield(key), key, id ]
    end
    entries
  end

  def validate_shortcuts
    projects, categories = @changed_shortcuts.partition { |_, key, _| key == "half_day_service_id" }
    valid_ids = self.class.shortcut_categories.where(id: categories.filter_map(&:last)).pluck(:id)
    categories.each do |attribute, key, id|
      next if valid_ids.include?(id)

      message = "请选择启用中的服务一级分类"
      errors.add(attribute, attribute == :base ? "#{HOME_SHORTCUTS.fetch(key)}：#{message}" : message)
    end
    projects.each { |attribute, _, id| validate_service(attribute, id, "半天陪诊") }
  end

  def banner_text?(value, limit)
    value.is_a?(String) && value.present? && value == value.strip && value.length <= limit && !value.match?(/[[:cntrl:]]|[\u2028\u2029]/)
  end

  def validate_banner(input, previous, banner, fields, common:)
    unless %w[0 1].include?(input["enabled"])
      errors.add(:base, "请确认是否启用服务推广")
      return
    end
    return if banner == previous

    enabled = banner["enabled"] == true
    fields.each do |key, (label, limit)|
      text = banner[key]
      next if !enabled && text.blank?

      errors.add(common ? :"home_#{key}" : :base, "#{label}须为 1 至 #{limit} 个字符，不能换行或在首尾留空") unless banner_text?(text, limit)
    end
    id = banner["service_id"]
    return if !enabled && (input["service_id"].blank? || (id.present? && id == previous["service_id"]))

    validate_service(common ? :home_service_id : :base, id, common ? "服务推广" : "横幅")
  end

  def validate_service(key, id, label)
    service = Service.for_sale.find_by(id: id) if id
    errors.add(key, "请为#{label}选择可售服务项目") unless service&.bookable!
  rescue Catalog::Error
    errors.add(key, "#{label}关联的服务项目暂不可售，请重新选择")
  end
end
