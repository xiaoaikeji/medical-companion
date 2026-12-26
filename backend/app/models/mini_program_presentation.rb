class MiniProgramPresentation
  include ActiveModel::Model

  APPEARANCES = %w[A B C].freeze
  Tab = Data.define(:url, :label, :link_type, :sort_order, :default_enabled)
  TABS = {
    "home" => Tab.new("/pages/index/index", "首页", "tab", 0, true),
    "feedback" => Tab.new("/pages/ucenter/feedback", "意见反馈", "page", 15, false),
    "profile" => Tab.new("/pages/ucenter/index", "我的", "tab", 20, true)
  }.freeze
  MAX_LABEL = 12
  # 留出右侧定稿插画的宽度，窄屏也保留两行标题和一行按钮。
  BANNER_TEXT = { "line_one" => [ "第一行标题", 11 ], "line_two" => [ "第二行标题", 11 ],
    "button" => [ "按钮文字", 12 ] }.freeze
  BANNER_FIELDS = [ :enabled, :service_id, *BANNER_TEXT.keys.map(&:to_sym) ].freeze
  SERVICE_SHORTCUTS = { "care" => "护理服务", "agency" => "代办服务", "family" => "长者陪伴" }.freeze
  attr_accessor :appearance, :tabs, :service_banner, :service_shortcuts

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
    banner = stored["service_banner"]
    shortcuts = stored["service_shortcuts"]
    new(appearance: stored.fetch("appearance", "A"), tabs: rows, service_banner: banner.is_a?(Hash) ? banner : {},
      service_shortcuts: shortcuts.is_a?(Hash) ? shortcuts.slice(*SERVICE_SHORTCUTS.keys) : {})
  end

  # 旧表单没有横幅字段。关闭时保留原内容，不能把缺失的开关解释为关闭。
  def edit_banner(input)
    @submitted_banner = input
    @previous_banner = service_banner || {}
    row = input["enabled"] == "0" ? @previous_banner.merge(input) : input
    self.service_banner = BANNER_TEXT.keys.to_h { |key| [ key, row[key].to_s ] }.merge(
      "enabled" => input["enabled"] == "1", "service_id" => Directory.id(row["service_id"]))
    self.service_banner = {} if !service_banner["enabled"] && service_banner["service_id"].nil? &&
      BANNER_TEXT.keys.all? { |key| service_banner[key].blank? }
  end

  def public_service_banner
    row = service_banner
    return unless appearance == "A" && row.is_a?(Hash) && row["enabled"] == true
    return unless (id = Directory.id(row["service_id"])) && BANNER_TEXT.all? { |key, (_, limit)| banner_text?(row[key], limit) }

    { service_id: id, line_one: row["line_one"], line_two: row["line_two"], button: row["button"] }
  end

  # 只替换本次表单明确提交的入口。留空单独关闭，不继承其它应用或首页分类。
  def edit_shortcuts(input)
    @changed_shortcuts = {}
    self.service_shortcuts = (service_shortcuts || {}).dup
    input.slice(*SERVICE_SHORTCUTS.keys).each do |key, raw|
      if raw == "" || raw == "off"
        service_shortcuts.delete(key)
        next
      end
      id = Directory.id(raw)
      next if id && service_shortcuts[key] == id

      @changed_shortcuts[key] = service_shortcuts[key] = id
    end
  end

  def public_service_shortcuts(catalog)
    return {} unless appearance == "A"

    service_shortcuts.to_h.select { |_, id| id.is_a?(Integer) && catalog.category?(id) }
  end

  validate :validate_shortcuts, if: -> { @changed_shortcuts.present? }
  validate :validate_banner, if: -> { @submitted_banner }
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
    result = { "appearance" => appearance, "tabs" => rows }
    result["service_banner"] = service_banner if service_banner.present?
    result["service_shortcuts"] = service_shortcuts if service_shortcuts.present?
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

  def validate_shortcuts
    valid_ids = self.class.shortcut_categories.where(id: @changed_shortcuts.values.compact).pluck(:id)
    @changed_shortcuts.each do |key, id|
      errors.add(key, "请选择启用中的服务一级分类") unless valid_ids.include?(id)
    end
  end

  def banner_text?(value, limit)
    value.is_a?(String) && value.present? && value == value.strip && value.length <= limit && !value.match?(/[[:cntrl:]]|[\u2028\u2029]/)
  end

  def validate_banner
    unless %w[0 1].include?(@submitted_banner["enabled"])
      errors.add(:base, "请确认是否启用外观 A 服务横幅")
      return
    end
    return if service_banner == @previous_banner

    enabled = service_banner["enabled"] == true
    BANNER_TEXT.each do |key, (label, limit)|
      text = service_banner[key]
      next if !enabled && text.blank?

      errors.add(key, "#{label}须为 1 至 #{limit} 个字符，不能换行或在首尾留空") unless banner_text?(text, limit)
    end
    id = service_banner["service_id"]
    return if !enabled && (@submitted_banner["service_id"].blank? || (id.present? && id == @previous_banner["service_id"]))

    service = Service.for_sale.find_by(id: id) if id
    errors.add(:service_id, "请为横幅选择可售服务项目") unless service&.bookable!
  rescue Catalog::Error
    errors.add(:service_id, "横幅关联的服务项目暂不可售，请重新选择")
  end
end
