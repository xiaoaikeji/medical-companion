module Points
  class Settings
    include ActiveModel::Model
    DEFAULTS = { "redeem" => true, "per_yuan" => 100, "cap" => 10, "reward" => 1 }.freeze
    attr_accessor :valid_days, :expired_point_days, :revision, :reason, :redeem, :per_yuan, :cap, :reward

    def effective
      DEFAULTS.to_h do |key, default|
        value = public_send(key)
        next [ key, default ] if value.nil?
        if key == "cap"
          number = value.is_a?(BigDecimal) ? value.to_s("F") : value.to_s
          raise Error, "抵扣上限应为 0 到 100，最多两位小数" unless number.match?(/\A\d+(?:\.\d{1,2})?\z/) && number.to_d <= 100
          [ key, number.to_d.frac.zero? ? number.to_i : number.to_d.to_f ]
        elsif key == "redeem"
          raise Error, "请确认抵扣开关" unless [ true, false, "0", "1" ].include?(value)
          [ key, value == true || value == "1" ]
        else
          min = key == "per_yuan" ? 1 : 0
          max = key == "cap" ? 100 : 999_999
          raise Error, "请核对积分比例和上限" unless value.to_s.match?(/\A\d+\z/) && value.to_i.between?(min, max)
          [ key, value.to_i ]
        end
      end
    end

    validates :valid_days, format: { with: /\A(0|[1-9]\d{0,4})\z/, message: "请填写 0 至 99999 的整数，0 表示永久" }

    validates :expired_point_days, allow_nil: true, format: { with: /\A[1-9]\d{0,4}\z/, message: "请填写 1 至 99999 的整数" }

    def self.current(lock: false)
      raise Denied unless Points.enabled?

      if lock
        Setting.insert_all([ { key: "points" } ], unique_by: :key) unless Setting.exists?(key: "points")
      end
      values = Setting.lock(lock ? "FOR SHARE" : false).find_by(key: "points")&.settings || {}
      days = values.fetch("valid_days", Points.policy.default_days)
      raise Mismatch, "请核查#{Points.label}有效期设置" unless days.is_a?(Integer) && days.between?(0, 99_999)

      values = values.merge("cap" => BigDecimal(values["cap_bps"].to_s) / 100) if values.key?("cap_bps")
      values = values.merge("reward" => values["grant_per_yuan"]) if values.key?("grant_per_yuan")
      new(**values.slice(*DEFAULTS.keys).symbolize_keys, valid_days: days, revision: values.fetch("version", 0).to_s)
    end

    def save!(actor, confirmation: nil)
      ApplicationRecord.transaction(requires_new: true) do
        actor = Points.authorize!(actor, :configure)
        raise Error unless valid?

        Setting.insert_all([ { key: "points" } ], unique_by: :key)
        record = Setting.lock.find_by!(key: "points")
        before = self.class.current
        raise Conflict, "设置已变化，请刷新核对后再提交" unless before.revision == revision

        DEFAULTS.each_key { |key| public_send("#{key}=", before.public_send(key)) if public_send(key).nil? }
        begin
          rules = effective
        rescue Error => error
          errors.add(:base, error.message)
          raise
        end
        earlier, later = before.effective, rules
        if Points.policy == PeizhenPoints && !expired_point_days.nil?
          previous = update_expired_period
          earlier = earlier.merge("expired_point_days" => previous)
          later = later.merge("expired_point_days" => expired_point_days.to_i)
        end
        next if before.valid_days == valid_days.to_i && earlier == later

        version = revision.to_i + 1
        stored = rules.except("cap", "reward").merge("grant_per_yuan" => rules["reward"], "cap_bps" => (rules["cap"].to_d * 100).to_i)
        record.update!(settings: record.settings.except("cap", "reward").merge(stored).merge("valid_days" => valid_days.to_i, "version" => version))
        subsidy = PeizhenForecast.check!(record, actor, confirmation, reason: reason) if before.effective != rules
        Log.record!(category: "points", action: "points.configure", actor: actor, target: record,
          details: { subsidy: subsidy, before: earlier, after: later, days_before: before.valid_days, days_after: valid_days.to_i, version: version,
                     reason: subsidy&.dig(:reason), effective_at: Time.current.iso8601(6) }.compact)
      end
    end

    private

    # The points version covers this field. Coupon settings share the marketing row.
    def update_expired_period
      record = Setting.lock.find_by(key: "marketing")
      previous = PeizhenPoints.expired_point_days(record)
      return previous if previous == expired_point_days.to_i

      unless record
        Setting.insert_all([ { key: "marketing" } ], unique_by: :key)
        record = Setting.lock.find_by!(key: "marketing")
      end
      record.update!(settings: record.settings.merge("expired_point_days" => expired_point_days.to_i))
      previous
    end
  end
end
