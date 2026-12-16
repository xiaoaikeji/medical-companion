class WechatPaySettings
  include ActiveModel::Validations
  class Invalid < IntegrationSettings::ConfigurationError
    attr_reader :field

    def initialize(message, field: :base)
      @field = field
      super(message)
    end
  end

  SECTION = "wechat_pay"
  VERSIONS = { "v2" => "V2", "v3" => "V3" }.freeze
  COMMON = %w[version merchant_id notify_origin].freeze
  V2_TLS = %w[v2_certificate v2_private_key].freeze
  BACKUP = %w[backup_verification_id backup_verification_pem].freeze
  PEM_FIELDS = %w[v2_certificate v2_private_key v3_private_key verification_pem backup_verification_pem].freeze
  PUBLIC_FIELDS = (COMMON + %w[merchant_serial verification_id backup_verification_id]).freeze
  MATERIAL = {
    "v2" => %w[v2_api_key v2_certificate v2_private_key],
    "v3" => %w[v3_api_key merchant_serial v3_private_key verification_id verification_pem] + BACKUP
  }.freeze
  LABELS = { "version" => "接口版本", "merchant_id" => "普通商户号", "notify_origin" => "回调域名",
    "v2_api_key" => "APIv2 密钥", "v2_certificate" => "商户 API 证书", "v2_private_key" => "商户证书私钥",
    "v3_api_key" => "APIv3 密钥", "merchant_serial" => "商户证书序列号", "verification_id" => "微信支付公钥 ID 或平台证书序列号",
    "v3_private_key" => "商户签名私钥", "verification_pem" => "微信支付公钥或平台证书",
    "backup_verification_id" => "备用公钥 ID 或平台证书序列号", "backup_verification_pem" => "备用微信支付公钥或平台证书" }.freeze

  def initialize(record = Setting.find_by(key: SECTION), historical: false)
    @record = record
    @historical = historical
    @deployed_merchant = IntegrationSettings.read_with_source(:wechat_pay, :merchant_id, env_key: "WECHAT_PAY_MERCHANT_ID") { nil }.first
    @fields = LABELS.keys.index_with { |field| resolve(field) }
  end

  def value(field) = @fields.fetch(field).first
  def source(field) = @fields.fetch(field).last
  def stored? = @record&.settings.present?
  def revision = fingerprint([ @record&.settings || {}, @fields ])

  def changing_merchant?(merchant)
    value("merchant_id").present? && merchant.is_a?(String) && merchant.present? && merchant.strip != value("merchant_id")
  end

  def form_fields(input = nil)
    merchant = input&.[]("merchant_id")
    changing = public_value?("merchant_id", merchant) && changing_merchant?(merchant)
    @fields.to_h do |field, (active, source)|
      new_merchant_field = changing && !COMMON.include?(field)
      if PUBLIC_FIELDS.include?(field)
        entry = input&.[](field)
        entry = nil unless public_value?(field, entry)
        if new_merchant_field
          value = (entry unless previous_credential?(field, entry))
          source = "未配置"
        else
          value = entry || (active if public_value?(field, active))
        end
        [ field, IntegrationSettings.form_field(value, source, public: true) ]
      else
        [ field, new_merchant_field ? IntegrationSettings.form_field : IntegrationSettings.form_field(active, source) ]
      end
    end
  end

  def save(input, actor:, request: nil)
    fields = []
    audit = { category: "settings", action: "wechat_pay.update", actor: actor, request: request }
    Setting.transaction(requires_new: true) do
      record = locked_settings
      current = self.class.new(record)
      raise Invalid, "配置已变化，请刷新后再保存" unless current.revision == input["revision"]

      clearing = input["clear_settings"] == "1"
      switching = current.changing_merchant?(input["merchant_id"]) ||
        (input["version"].present? && input["version"] != current.value("version"))
      if clearing || switching
        previous = current.configured_material
        current.keep_merchant_overrides!
      end
      if clearing
        fields = LABELS.keys & record.settings.keys
        record.settings = {}
      else
        if switching && !current.changing_merchant?(input["merchant_id"])
          # Move ownership to the selected version; keep one stored copy per merchant/version.
          target = self.class.account_key(input["version"], current.value("merchant_id"))
          retained = Setting.find_by(key: target)&.settings || {}
          record.settings = record.settings.except(*MATERIAL.values.flatten, "backup_disabled", "v2_tls_disabled").merge(retained)
          current = self.class.new(record)
        end
        fields = update_fields!(record, current, input)
        verified = self.class.new(record).material!
        # Bind admin-entered overrides to their owner even when the merchant was supplied by ENV.
        if record.settings.keys.intersect?(MATERIAL.fetch(verified.fetch("version")))
          record.write_value("merchant_id", verified.fetch("merchant_id"))
          record.write_value("version", verified.fetch("version"))
        end
        Setting.where(key: self.class.account_key(*verified.values_at("version", "merchant_id"))).delete_all
      end
      record.save!
      verify_existing_orders!(previous) if previous
      Log.record!(**audit, target: record, details: { fields: fields })
    end
    true
  rescue IntegrationSettings::ConfigurationError, ActiveRecord::ActiveRecordError => error
    errors.add(error.is_a?(Invalid) ? error.field : :base, error.is_a?(Invalid) ? error.message : "微信支付配置保存失败，请核对部署配置")
    Log.record!(**audit, status: "failed", details: { fields: fields })
    false
  end

  def reserve!
    Setting.transaction do
      metadata = self.class.new(locked_settings).material!(check_optional: false).slice(*COMMON)
      ref = fingerprint(metadata)
      Setting.insert_all([ { key: "wechat_pay_profile:#{ref}", settings: metadata } ], unique_by: :key)
      metadata.slice("version", "merchant_id").merge("config_ref" => ref)
    end
  end

  def self.fetch!(ref)
    raise Invalid, "支付配置引用无效" unless ref.is_a?(String) && ref.match?(/\A[a-f0-9]{64}\z/)
    metadata = Setting.find_by(key: "wechat_pay_profile:#{ref}")&.settings
    raise Invalid, "找不到原支付配置" unless metadata

    for_order!(metadata)
  end

  def self.for_order!(metadata)
    version, merchant, origin = metadata.values_at(*COMMON)
    raise Invalid, "原支付配置无效" unless VERSIONS.key?(version) && merchant.to_s.match?(/\A[0-9]{1,32}\z/) && IntegrationSettings.https_origin?(origin)

    active = new
    if active.value("version") == version && active.value("merchant_id") == merchant
      material = active.configured_material
      return material.merge("notify_origin" => origin) if material
    end
    key = account_key(version, merchant)
    overrides = Setting.find_by(key: key)&.settings || {}
    context = Setting.new(key: key, settings: overrides.merge(metadata.slice(*COMMON)))
    new(context, historical: true).material!(check_optional: false)
  end

  def self.account_key(version, merchant) = "wechat_pay_account:#{version}:#{merchant}"

  # Preserve only ciphertext and flags already submitted through the admin form.
  # Deployed credentials must always be resolved from their external source.
  def keep_merchant_overrides!
    version, merchant = value("version"), value("merchant_id")
    return unless VERSIONS.key?(version) && merchant.present?

    values = @record.settings.slice(*MATERIAL.fetch(version), "backup_disabled", "v2_tls_disabled")
    return if values.empty?

    account = Setting.find_or_initialize_by(key: self.class.account_key(version, merchant))
    account.update!(settings: values)
  end

  def configured_material
    material!(check_optional: false) if value("merchant_id").present?
  rescue Invalid
    # A partial or invalid deployment can still be replaced in the settings form.
    nil
  end

  def v2_refund_problem
    self.class.refund_tls!((V2_TLS + %w[merchant_id]).index_with { |field| value(field) })
    nil
  rescue Invalid => error
    error.message
  end

  def material!(check_optional: true)
    version = value("version")
    raise Invalid, "请选择 V2 或 V3" unless VERSIONS.key?(version)
    material = (COMMON + MATERIAL.fetch(version)).index_with do |field|
      item = value(field)
      unless (V2_TLS + BACKUP).include?(field) || (item.is_a?(String) && item.present?)
        raise Invalid.new("请填写有效的#{LABELS.fetch(field)}", field: field)
      end
      item
    end.compact
    raise Invalid, "普通商户号格式无效" unless material["merchant_id"].match?(/\A[0-9]{1,32}\z/)
    unless IntegrationSettings.https_origin?(material["notify_origin"])
      raise Invalid, "回调域名须为公网 HTTPS 地址"
    end
    material["notify_origin"] = material["notify_origin"].delete_suffix("/")
    api_key = material.fetch("#{version}_api_key")
    raise Invalid, "API 密钥须为 32 位 ASCII 字符" unless api_key.match?(/\A[!-~]{32}\z/)
    if version == "v2"
      self.class.refund_tls!(material) if check_optional && V2_TLS.any? { |field| material.key?(field) }
    else
      validate_v3!(material, check_dates: check_optional)
    end
    material
  end

  def self.refund_tls!(material)
    V2_TLS.each do |field|
      raise Invalid.new("发起退款前请在「微信支付」补齐#{LABELS.fetch(field)}", field: field) if material[field].blank?
    end
    cert = certificate!(material.fetch("v2_certificate"), "v2_certificate")
    unless cert.subject.to_a.any? { |name, id, _| name == "CN" && id == material.fetch("merchant_id") }
      raise Invalid.new("商户 API 证书的商户号与配置不匹配", field: "v2_certificate")
    end
    key = private_key!(material, "v2_private_key")
    raise Invalid.new("商户证书私钥与商户 API 证书不匹配", field: "v2_private_key") unless cert.check_private_key(key)
    { client_cert: cert, client_key: key }
  end

  def self.private_key!(material, field)
    key = OpenSSL::PKey::RSA.new(material.fetch(field), "")
    return key if key.private? && key.n.num_bits == 2048
    raise Invalid.new("请填写 RSA 2048 位商户私钥", field: field)
  rescue OpenSSL::OpenSSLError, ArgumentError
    raise Invalid.new("商户私钥的 PEM 格式无效", field: field), cause: nil
  end

  def self.certificate!(pem, field, check_dates: true)
    cert = OpenSSL::X509::Certificate.new(pem)
    if check_dates && !Time.current.between?(cert.not_before, cert.not_after)
      raise Invalid.new("#{LABELS.fetch(field)}不在有效期内，请更新证书", field: field)
    end
    cert
  rescue OpenSSL::OpenSSLError
    raise Invalid.new("证书的 PEM 格式无效", field: field), cause: nil
  end

  private

  def verify_existing_orders!(previous)
    identity = previous.slice("merchant_id", "version")
    return unless Setting.where("starts_with(key, ?)", "wechat_pay_profile:").where("settings @> ?::jsonb", identity.to_json).exists?

    current = self.class.for_order!(previous.slice(*COMMON))
    if previous["version"] == "v2" && V2_TLS.all? { |field| previous[field].present? }
      self.class.refund_tls!(current)
    end
  rescue Invalid
    raise Invalid, "请先为原商户 #{identity.fetch('merchant_id')} 保留 #{identity.fetch('version')} 的有效支付及退款凭据，再切换或清除配置"
  end

  def locked_settings
    Setting.insert_all([ { key: SECTION } ], unique_by: :key)
    Setting.lock.find_by!(key: SECTION)
  end

  def update_fields!(record, current, input)
    version = input.fetch("version", current.value("version"))
    raise Invalid, "请选择 V2 或 V3" unless VERSIONS.key?(version)
    fields = (COMMON + MATERIAL.fetch(version)) & input.keys
    raise Invalid, "配置格式无效" unless fields.all? { |field| input[field].is_a?(String) }
    if current.changing_merchant?(input["merchant_id"])
      (MATERIAL.fetch(version) & fields).each do |field|
        if current.previous_credential?(field, input[field])
          raise Invalid.new("商户号已更换，请填写新商户的#{LABELS.fetch(field)}", field: field)
        end
      end
      record.write_value("deployment_merchant", current.value("merchant_id")) unless record.settings["deployment_merchant"]
      retained = Setting.find_by(key: self.class.account_key(version, input.fetch("merchant_id").strip))
      record.settings = record.settings.except(*MATERIAL.values.flatten, "backup_disabled", "v2_tls_disabled").merge(retained&.settings || {})
    end
    replacements = fields.index_with { |field| normalize(field, input.fetch(field)) }
      .select { |field, candidate| candidate.present? && candidate != current.value(field) }
    replacements.each { |field, candidate| record.write_value(field, candidate) }
    fields = replacements.keys
    optional, flag, remove = if version == "v2"
      [ V2_TLS, "v2_tls_disabled", "remove_v2_certificate" ]
    else
      [ BACKUP, "backup_disabled", "remove_backup" ]
    end
    if input[remove] == "1"
      optional.each { |field| record.write_value(field, nil) }
      record.write_value(flag, true)
      fields |= optional
    elsif fields.intersect?(optional)
      record.write_value(flag, nil)
    end
    fields
  end

  def resolve(field)
    return [ nil, "未配置" ] if (BACKUP.include?(field) && @record&.settings&.[]("backup_disabled")) ||
      (V2_TLS.include?(field) && @record&.settings&.[]("v2_tls_disabled"))
    value, source = IntegrationSettings.read_with_source(:wechat_pay, field.to_sym, env_key: "WECHAT_PAY_#{field.upcase}") do
      Setting.decode_value(SECTION, field, @record&.settings&.fetch(field, nil))
    end
    if !COMMON.include?(field) && source != "系统配置"
      merchant = @record&.settings&.[]("merchant_id") || @deployed_merchant
      owner = @deployed_merchant || @record&.settings&.[]("deployment_merchant")
      global_allowed = merchant.nil? || owner == merchant || (!@historical && owner.nil?)
      if merchant.is_a?(String) && merchant.match?(/\A[0-9]{1,32}\z/)
        scoped = ENV["WECHAT_PAY_#{merchant}_#{field.upcase}"].presence
        return normalized_field(field, scoped, "环境变量") if scoped
        return normalized_field(field, value, source) if global_allowed && source == "环境变量"

        scoped = Rails.application.credentials.dig(:wechat_pay_merchants, merchant.to_sym, field.to_sym)
        return normalized_field(field, scoped, "Rails credentials") if scoped.present?
      end
      return [ nil, "未配置" ] unless global_allowed
    end
    normalized_field(field, value, source)
  rescue IntegrationSettings::ConfigurationError
    [ nil, "系统配置（解密失败）" ]
  end

  def normalized_field(field, value, source)
    return [ "v3", "系统默认" ] if field == "version" && value.nil?
    return [ nil, "部署配置无效" ] if !value.nil? && !value.is_a?(String)
    value = normalize(field, value) if value
    return [ nil, "部署配置无效" ] if field == "version" && !VERSIONS.key?(value)
    source = "加密数据库" if source == "系统配置" && Setting.secret_fields(SECTION).include?(field)
    [ value, source ]
  end

  def public_value?(field, value)
    return false unless value.is_a?(String)

    case field
    when "version" then VERSIONS.key?(value)
    when "merchant_id" then value.match?(/\A[0-9]{1,32}\z/)
    when "notify_origin" then IntegrationSettings.https_origin?(value)
    when "merchant_serial" then value.match?(/\A[0-9A-Fa-f]{1,64}\z/)
    else value.match?(/\A(?:PUB_KEY_ID_\d+|[0-9A-Fa-f]+)\z/)
    end
  end

  def normalize(field, value)
    value = value.gsub("\r\n", "\n").strip
    return value unless PEM_FIELDS.include?(field) && !value.include?("\n")

    # Single-line controls submit pasted PEM without its original line breaks.
    value.gsub(%r{(-----BEGIN ([A-Z0-9 ]+)-----)([A-Za-z0-9+/= \t]+?)(-----END \2-----)}) do
      opening, _label, body, closing = Regexp.last_match.captures
      [ opening, *body.delete(" \t").scan(/.{1,64}/), closing ].join("\n")
    end
  end

  protected

  # The same platform certificate can be pasted into either verification slot.
  def previous_credential?(field, entry)
    return false if entry.blank?
    candidate = normalize(field, entry)
    case field
    when "verification_id", "backup_verification_id"
      %w[verification_id backup_verification_id].any? { |name| candidate.casecmp?(value(name).to_s) }
    when "verification_pem", "backup_verification_pem"
      %w[verification_pem backup_verification_pem].any? { |name| candidate == value(name) }
    else
      candidate == value(field)
    end
  end

  private

  def fingerprint(values)
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, JSON.generate(values))
  end

  def validate_v3!(material, check_dates:)
    private_key = self.class.private_key!(material, "v3_private_key")
    raise Invalid, "商户证书序列号格式无效" unless material["merchant_serial"].match?(/\A[0-9A-Fa-f]{1,64}\z/)
    material["merchant_serial"] = material["merchant_serial"].upcase
    [ %w[verification_id verification_pem], BACKUP ].each do |id_field, pem_field|
      id, pem = material.values_at(id_field, pem_field)
      next unless id || pem
      raise Invalid.new("请补齐验签材料的 ID 或序列号", field: id_field) unless id
      raise Invalid.new("请补齐对应的微信支付验签材料", field: pem_field) unless pem
      if pem.start_with?("-----BEGIN CERTIFICATE-----")
        cert = self.class.certificate!(pem, pem_field, check_dates: check_dates)
        raise Invalid.new("微信支付平台证书序列号不匹配", field: id_field) unless cert.serial.to_s(16).casecmp?(id)
        material[id_field] = id.upcase
        key = cert.public_key
      else
        raise Invalid.new("微信支付公钥 ID 格式无效", field: id_field) unless id.match?(/\APUB_KEY_ID_\d+\z/)
        key = OpenSSL::PKey::RSA.new(pem, "")
      end
      unless key.is_a?(OpenSSL::PKey::RSA) && !key.private? && key.n.num_bits == 2048 && key.n != private_key.n
        raise Invalid.new("请填写微信支付的 RSA 2048 位验签公钥", field: pem_field)
      end
    rescue OpenSSL::OpenSSLError, ArgumentError
      raise Invalid.new("验签材料的 PEM 格式无效", field: pem_field), cause: nil
    end
    if material["verification_id"] == material["backup_verification_id"]
      raise Invalid.new("主备验签材料的标识须不同", field: "backup_verification_id")
    end
  end
end
