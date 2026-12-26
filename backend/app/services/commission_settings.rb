# Global defaults for new orders. Estimates and their inputs never update a
# signed order or a fund. Keep unrelated operations settings out of forms/logs.
class CommissionSettings
  include ActiveModel::Model

  ACTION = "commission.settings"
  TERMS = { "rate" => "rate_bps", "overtime" => "overtime_bps", "days" => "settle_days" }.freeze
  ESTIMATES = { "cost" => "cost_cents", "reserve" => "reserve_cents", "travel" => "travel_cents",
    "minutes" => "travel_minutes", "hourly" => "hourly_cents" }.freeze
  FIELDS = TERMS.merge(ESTIMATES).freeze
  LABELS = { "rate" => "基础佣金比例", "overtime" => "加时佣金比例", "days" => "完单后结算",
    "cost" => "每单直接成本", "reserve" => "每单保留目标", "travel" => "个人交通等支出",
    "minutes" => "往返时间", "hourly" => "预期最低时薪" }.freeze
  SUGGESTIONS = { "rate_bps" => 8000, "overtime_bps" => 10_000, "settle_days" => 3 }.freeze
  UNITS = { "rate" => "%", "overtime" => "%", "days" => "天", "minutes" => "分钟" }.freeze
  attr_accessor :revision, :reason, *FIELDS.keys
  attr_reader :unpublished

  def self.allowed?(scope, actor)
    Catalog.source == PeizhenCatalog && Directory::Change.manage?(scope, actor)
  end

  def self.records(lock: false)
    rows = Setting.where(key: %w[commission operations]).order(:key).lock(lock).index_by(&:key)
    rows["commission"] ||= Setting.new(key: "commission")
    rows["operations"] ||= Setting.new(key: "operations")
    rows
  end

  def self.values(rows)
    forecast = rows.fetch("operations").settings.fetch("forecast", {})
    raise Catalog::Error, "收益预览设置异常，请先核对原记录" unless forecast.is_a?(Hash)
    data = rows.fetch("commission").settings.slice(*TERMS.values).merge(forecast.slice(*ESTIMATES.values))
    data.each do |key, value|
      unless value.is_a?(Integer) && value >= 0 && (!key.end_with?("_bps") || value <= 10_000)
        raise Catalog::Error, "请先核实原#{LABELS.fetch(FIELDS.key(key))}"
      end
    end
    data
  end

  def self.revision_for(actor, rows, service: nil)
    basis = rows.values_at("commission", "operations").map { |row| [ row.id, row.updated_at&.iso8601(6) ] }
    Rails.application.message_verifier("commission-settings").generate(
      Digest::SHA256.hexdigest([ actor.id, service && [ service.id, service.lock_version ], basis, values(rows) ].to_json))
  end

  def self.display(key, value)
    return if value.nil?
    key.in?(%w[minutes days]) ? value.to_s : Yuan.format(value, unit: false)
  end

  def self.current(actor)
    raise Patients::Denied unless allowed?(Admins::UserAccess.new(actor), actor)
    rows = records
    data = values(rows)
    form = new(revision: revision_for(actor, rows))
    form.load_values(data)
    form
  end

  def load_values(data)
    @unpublished = TERMS.values - data.keys
    FIELDS.each do |key, name|
      public_send("#{key}=", self.class.display(key, data.fetch(name, SUGGESTIONS[name])))
    end
  end

  def self.percent(text, label)
    unless text.is_a?(String) && text.match?(/\A\d+(?:\.\d{1,2})?\z/) && text.to_d <= 100
      raise Catalog::Error, "#{label}请填写 0 到 100，最多两位小数"
    end
    (text.to_d * 100).to_i
  end

  def save!(admin, preview: false, confirmation: nil)
    raise Patients::Denied unless admin.is_a?(Admin) && admin.persisted?
    Setting.uncached do
      Setting.transaction(requires_new: true) do
        actor = Admin.lock.find(admin.id)
        Setting.lock.find_by!(key: "admin_user_access:#{actor.id}")
        raise Patients::Denied unless self.class.allowed?(Admins::UserAccess.new(actor), actor)
        Category.synchronize!
        rows = self.class.records(lock: true)
        before = self.class.values(rows)
        @unpublished = TERMS.values - before.keys
        raise Catalog::Error, "佣金设置已变化，请刷新后重新核对" unless revision == self.class.revision_for(actor, rows)
        after = parsed
        next if before == after && !preview

        record = rows.fetch("commission")
        record.update!(settings: record.settings.merge(after.slice(*TERMS.values))) if before.slice(*TERMS.values) != after.slice(*TERMS.values)
        if before.slice(*ESTIMATES.values) != after.slice(*ESTIMATES.values)
          operations = rows.fetch("operations")
          forecast = operations.settings.fetch("forecast", {}).except(*ESTIMATES.values).merge(after.slice(*ESTIMATES.values))
          operations.update!(settings: operations.settings.merge("forecast" => forecast))
        end
        subsidy = PeizhenForecast.check!(record, actor, confirmation, preview: preview, reason: reason, basis: [ revision, after ])
        Log.record!(actor: actor, action: ACTION, category: "settings", target: record,
          details: { before: before, after: after, subsidy: subsidy, effective_at: Time.current.iso8601(6),
            operations_id: rows["operations"].id, version: [ record, rows["operations"] ].map { |row| row.updated_at&.iso8601(6) } }.compact)
      end
    end
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    raise Catalog::Error, "未保存，请刷新后核对原值"
  end

  private

  def parsed
    FIELDS.to_h do |key, name|
      text = public_send(key)
      raise Catalog::Error, "请刷新后提交完整的佣金设置" unless text.is_a?(String)
      text = text.strip
      next [ name, nil ] if text.empty? && ESTIMATES.key?(key)
      value = case key
      when "rate", "overtime"
        self.class.percent(text, LABELS.fetch(key))
      when "minutes", "days"
        raise Catalog::Error, "#{LABELS.fetch(key)}请填写非负整数" unless text.match?(/\A\d{1,8}\z/)
        raise Catalog::Error, "结算日期超出范围" if key == "days" && (Time.current + text.to_i.days).year > 9999
        text.to_i
      else
        Marketing::Configuration.cents(text)
      end
      [ name, value ]
    rescue Marketing::Error => error
      raise Catalog::Error, "#{LABELS.fetch(key)}请核对，#{error.message}"
    end.compact
  end
end
