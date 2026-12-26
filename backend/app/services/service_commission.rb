class ServiceCommission
  FIELDS = %i[commission_mode commission_rate commission_fixed overtime_rate commission_revision].freeze
  MODES = { "inherit" => "沿用平台", "rate" => "按比例", "fixed" => "固定金额" }.freeze
  KEYS = %w[mode rate_bps fixed_cents overtime_bps].freeze

  def self.read(service)
    terms = service.rules.fetch("commission", {})
    unless terms.is_a?(Hash) && terms.fetch("mode", "rate").in?(%w[rate fixed]) &&
        terms.slice("rate_bps", "overtime_bps").values.all? { |v| v.is_a?(Integer) && v.between?(0, 10_000) } &&
        (terms["mode"] == "fixed" ? terms["fixed_cents"].is_a?(Integer) && terms["fixed_cents"] >= 0 && !terms.key?("rate_bps") :
          !terms.key?("fixed_cents") && (!terms.key?("mode") || terms.key?("rate_bps")))
      raise Catalog::Error, "请先核实项目的原佣金设置"
    end
    terms
  end

  Editor = Data.define(:project, :policy, :revision)

  def self.editor(service, actor)
    platform = CommissionSettings.records
    Editor.new(read(service), CommissionSettings.values(platform), CommissionSettings.revision_for(actor, platform, service: service))
  rescue Catalog::Error
    nil
  end

  def self.summary(service)
    read(service)
    policy = CommissionSettings.values(CommissionSettings.records)
    basic, extra = describe(PeizhenMarketing.commission(service, policy))
    values = { "基础佣金" => basic == "沿用平台" ? "平台尚未设置" : basic }
    if service.rules["overtime"]
      values["加时佣金"] = extra == "沿用平台" ? "平台尚未设置" : extra
    end
    days = policy["settle_days"]
    values["完单后结算"] = case days
    when 0 then "立即核实"
    when Integer then "#{days} 天"
    else "平台尚未设置"
    end
    values
  rescue Catalog::Error
    { "服务佣金" => "原设置待核实" }
  end

  def self.describe(terms)
    return unless terms.is_a?(Hash)
    basic = if terms["mode"] == "fixed" && terms["fixed_cents"].is_a?(Integer)
      "固定 #{Yuan.format(terms['fixed_cents'])}"
    elsif terms["rate_bps"].is_a?(Integer)
      "#{Yuan.format(terms['rate_bps'], unit: false)}%"
    else
      "沿用平台"
    end
    overtime = terms["overtime_bps"]
    [ basic, overtime.is_a?(Integer) ? "#{Yuan.format(overtime, unit: false)}%" : "沿用平台" ]
  end

  def self.apply!(service, input, actor)
    return unless input.slice(*FIELDS).any?

    settings = CommissionSettings.records
    unless input[:commission_revision] == CommissionSettings.revision_for(actor, settings, service: service)
      raise Catalog::Error, "佣金设置已变化，请刷新并核对项目佣金"
    end
    prior = read(service)
    terms = prior.except(*KEYS)
    mode = input[:commission_mode]
    rate = input[:commission_rate].presence
    fixed = input[:commission_fixed].presence
    extra = input[:overtime_rate]
    unless MODES.key?(mode) && (mode == "rate") == rate.present? && (mode == "fixed") == fixed.present? && extra.is_a?(String)
      raise Catalog::Error, "请按所选方式填写一项基础佣金"
    end
    terms["mode"] = mode unless mode == "inherit"
    terms["rate_bps"] = CommissionSettings.percent(rate, "基础佣金比例") if rate
    terms["fixed_cents"] = Marketing::Configuration.cents(fixed) if fixed
    terms["overtime_bps"] = CommissionSettings.percent(extra, "加时佣金比例") if extra.present?
    if terms.empty?
      service.rules = service.rules.except("commission")
    else
      service.rules = service.rules.merge("commission" => terms)
    end
  end
end
