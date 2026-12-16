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
  attr_accessor :appearance, :tabs

  def self.for(app)
    stored = app.page_presentation
    saved_tabs = stored.fetch("tabs", {})
    rows = TABS.to_h do |key, tab|
      row = saved_tabs.fetch(key) do
        { "label" => tab.label, "enabled" => tab.default_enabled, "sort_order" => tab.sort_order }
      end
      [ key, row ]
    end
    new(appearance: stored.fetch("appearance", "A"), tabs: rows)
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
    { "appearance" => appearance, "tabs" => rows }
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
end
