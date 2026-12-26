module Appointments
  class ComplaintRules
    ACTION = "appointment.complaint_hours"
    DEFAULTS = { "respond_hours" => 24, "resolve_hours" => 72 }.freeze

    def self.read(record)
      DEFAULTS.merge(record&.settings.to_h.slice(*DEFAULTS.keys))
    end

    def self.snapshot(now)
      hours = read(Setting.lock("FOR SHARE").find_by(key: "reviews"))
      unless hours.values.all? { |h| h.is_a?(Integer) && h.positive? }
        raise Catalog::Error, "请核实投诉办理时限"
      end
      hours.merge("respond_by" => (now + hours["respond_hours"].hours).iso8601(6),
        "resolve_by" => (now + hours["resolve_hours"].hours).iso8601(6))
    end

    def self.version(record)
      Checkout.fingerprint([ record&.id, record&.updated_at&.iso8601(6), read(record) ].to_json)
    end

    def self.save!(admin, revision, values)
      raise Patients::Denied unless admin.is_a?(Admin) && admin.persisted?
      Setting.uncached do
        Setting.transaction(requires_new: true) do
          actor = Admin.lock.find(admin.id)
          Setting.lock.find_by!(key: "admin_user_access:#{actor.id}")
          raise Patients::Denied unless Directory::Change.manage?(Admins::UserAccess.new(actor), actor)
          record = Setting.lock.find_by(key: "reviews")
          raise Catalog::Error, "投诉时限已更新，请刷新后核对" unless version(record) == revision
          hours = DEFAULTS.keys.index_with do |key|
            value = values[key]
            raise Catalog::Error, "请按正整数填写小时数" unless value.is_a?(String) && value.match?(/\A[1-9]\d{0,7}\z/)
            raise Catalog::Error, "截止时间超出可记录的日期范围" if (Time.current + value.to_i.hours).year > 9999
            value.to_i
          end
          before = read(record)
          next if before == hours
          record ||= Setting.new(key: "reviews")
          record.update!(settings: record.settings.merge(hours))
          Log.record!(actor: actor, category: "settings", target: record, action: ACTION, details: { before: before, after: hours })
        end
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      raise Catalog::Error, "未保存，请刷新后核对原值"
    end
  end
end
