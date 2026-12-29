module Withdrawals
  class Rules
    include ActiveModel::Model

    CHANNELS = { "wechat" => "微信", "bank" => "银行卡" }.freeze
    FIELDS = { "account" => "收款账号", "name" => "收款人姓名", "bank" => "开户行" }.freeze
    DEFAULTS = { "min_cents" => 1000, "daily_limit" => 1, "fee_cents" => 0 }.freeze
    ACTION = "withdrawal.settings"
    MAX = 2**63 - 1
    attr_accessor :revision, :minimum, :limit, :fee, :compensation, :wechat, :bank, :wechat_fields, :bank_fields

    def self.fields(code) = code == "wechat" ? FIELDS.except("bank") : FIELDS

    def self.read(record)
      raw = record&.settings || {}
      rules = DEFAULTS.merge(raw.slice(*DEFAULTS.keys))
      channels = raw.fetch("channels", {})
      unless rules.values.all? { |n| n.is_a?(Integer) && n.between?(0, MAX) } && channels.is_a?(Hash)
        raise Catalog::Error, "请核实提现设置"
      end
      rules["channels"] = CHANNELS.keys.index_with do |code|
        entry = channels.fetch(code, {})
        raise Catalog::Error, "请核实收款方式" unless entry.is_a?(Hash)
        keys = entry.fetch("required", [])
        unless keys.is_a?(Array) && (keys - fields(code).keys).empty? && [ true, false ].include?(entry.fetch("enabled", false))
          raise Catalog::Error, "请核实收款必填项"
        end
        { "enabled" => entry["enabled"] == true, "required" => ([ "account" ] | keys) }
      end
      rules
    end

    def self.current
      record = Setting.find_by(key: "withdrawal")
      data = read(record)
      reference = record&.settings&.fetch("compensation_cents", nil)
      unless reference.nil? || (reference.is_a?(Integer) && reference.between?(0, MAX))
        raise Catalog::Error, "请核实补偿参考金额"
      end
      form = new(minimum: Yuan.format(data["min_cents"], unit: false), limit: data["daily_limit"],
        fee: Yuan.format(data["fee_cents"], unit: false), revision: version(record))
      form.compensation = Yuan.format(reference, unit: false) unless reference.nil?
      data["channels"].each do |code, channel|
        form.public_send("#{code}=", channel["enabled"] ? "1" : "0")
        form.public_send("#{code}_fields=", channel["required"])
      end
      form
    end

    def self.version(record)
      return "new" unless record
      Digest::SHA256.hexdigest([ record.id, record.updated_at.iso8601(6), record.settings ].to_json)
    end

    def save!(admin)
      Admins::UserAccess.with_order_handler(admin) do |_, actor|
        raise Patients::Denied unless Admins::UserAccess.new(actor).manage_withdrawals?
        record = Setting.lock.find_by(key: "withdrawal")
        raise Catalog::Error, "提现设置已更新，请刷新后核对" unless revision == self.class.version(record)
        before = self.class.read(record)
        record ||= Setting.new(key: "withdrawal")
        values = record.settings.deep_dup
        values.merge!("min_cents" => cents(minimum), "daily_limit" => count, "fee_cents" => cents(fee))
        unless compensation.nil?
          if compensation == ""
            values.delete("compensation_cents")
          else
            values["compensation_cents"] = reference_cents
          end
        end
        channels = values["channels"] ||= {}
        CHANNELS.each_key do |code|
          enabled = public_send(code)
          required = (public_send("#{code}_fields") || []).reject(&:blank?)
          unless enabled.in?(%w[0 1]) && (required - self.class.fields(code).keys).empty?
            raise Catalog::Error, "请核对收款方式和必填项"
          end
          (channels[code] ||= {}).merge!("enabled" => enabled == "1", "required" => ([ "account" ] | required))
        end
        next if record.persisted? && record.settings == values
        before.merge!(record.settings.slice("compensation_cents"))
        record.update!(settings: values)
        Log.record!(action: ACTION, category: "settings", actor: actor, target: record,
          details: { before: before, after: self.class.read(record).merge(values.slice("compensation_cents")) })
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      raise Catalog::Error, "提现设置已更新，请刷新后核对"
    end

    private

    def count
      return limit.to_i if limit.to_s.match?(/\A\d{1,19}\z/) && limit.to_i <= MAX
      raise Catalog::Error, "每日申请次数请填写非负整数"
    end

    def reference_cents
      cents(compensation)
    rescue Catalog::Error
      errors.add(:compensation, "请填非负金额，最多两位小数。留空可清除。")
      raise
    end

    def cents(value)
      if value.to_s.match?(/\A\d{1,17}(?:\.\d{1,2})?\z/)
        amount = (BigDecimal(value.to_s) * 100).to_i
        return amount if amount <= MAX
      end
      raise Catalog::Error, "金额请按元填写，最多两位小数"
    end
  end
end
