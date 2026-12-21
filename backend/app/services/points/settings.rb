module Points
  class Settings
    include ActiveModel::Model
    attr_accessor :valid_days, :revision, :reason

    validates :valid_days, format: { with: /\A(0|[1-9]\d{0,4})\z/, message: "请填写 0 至 99999 的整数，0 表示永久" }
    validate { errors.add(:reason, "请填写文字说明") if reason.present? && !reason.is_a?(String) }
    validates :reason, presence: { message: "请填写修改原因" }, length: { maximum: 300, message: "最多 300 字" }

    def self.current(lock: false)
      raise Denied unless Points.enabled?

      if lock
        Setting.insert_all([ { key: "points" } ], unique_by: :key) unless Setting.exists?(key: "points")
      end
      values = Setting.lock(lock ? "FOR SHARE" : false).find_by(key: "points")&.settings || {}
      days = values.fetch("valid_days", Points.policy.default_days)
      raise Mismatch, "请核查#{Points.label}有效期设置" unless days.is_a?(Integer) && days.between?(0, 99_999)

      new(valid_days: days, revision: values.fetch("version", 0).to_s)
    end

    def save!(actor)
      ApplicationRecord.transaction(requires_new: true) do
        actor = Points.authorize!(actor, :configure)
        raise Error unless valid?

        Setting.insert_all([ { key: "points" } ], unique_by: :key)
        record = Setting.lock.find_by!(key: "points")
        before = self.class.current
        raise Conflict, "设置已变化，请刷新核对后再提交" unless before.revision == revision

        next if before.valid_days == valid_days.to_i

        version = revision.to_i + 1
        record.update!(settings: record.settings.merge("valid_days" => valid_days.to_i, "version" => version))
        Log.record!(category: "points", action: "points.configure", actor: actor, target: record,
          details: { days_before: before.valid_days, days_after: valid_days.to_i, version: version,
                     reason: reason.strip, effective_at: Time.current.iso8601(6) })
      end
    end
  end
end
