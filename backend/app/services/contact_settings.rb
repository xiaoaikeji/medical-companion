class ContactSettings
  include ActiveModel::Model

  FIELDS = %w[consult_requires_login consult_corp_id consult_url].freeze
  attr_reader :revision, :public_values

  def initialize
    @public_values = { "consult_requires_login" => false }.merge(Setting.find_by(key: "contact")&.settings.to_h.slice(*FIELDS))
    @revision = Digest::SHA256.hexdigest(@public_values.to_json)
  end

  def form_field(key)
    value = public_values[key]
    value = value ? "1" : "0" if key == "consult_requires_login"
    IntegrationSettings.form_field(value, value.nil? ? "未配置" : "系统配置", public: true)
  end

  def save(input, actor:, request:)
    flag, corp, url = input.values_at(*FIELDS).map { |v| v.to_s.strip.presence }
    @public_values = FIELDS.zip([ flag == "1", corp, url ]).to_h.compact
    errors.add(:consult_requires_login, "请选择是否需要登录") unless flag.in?(%w[0 1])
    if corp || url
      errors.add(:consult_corp_id, "请填写有效的企业 ID") unless corp.to_s.match?(/\A[a-zA-Z0-9_-]{1,64}\z/)
      errors.add(:consult_url, "请填写有效的微信客服链接") unless url.to_s.match?(%r{\Ahttps://work\.weixin\.qq\.com/kfid/[\w-]+\z})
    end
    return false if errors.any?

    Setting.transaction do
      Setting.insert_all([ { key: "contact" } ], unique_by: :key)
      record = Setting.lock.find_by!(key: "contact")
      unless input[:revision] == self.class.new.revision
        errors.add(:base, "配置已变化，请刷新后重试")
        raise ActiveRecord::Rollback
      end
      fields = FIELDS.select { |key| record.settings[key] != public_values[key] }
      record.update!(settings: public_values)
      Log.record!(category: "settings", action: "contact.update", actor: actor, request: request, target: record, details: { fields: fields })
      true
    end
  rescue ActiveRecord::ActiveRecordError
    errors.add(:base, "客服设置未保存，请重试")
    false
  end
end
