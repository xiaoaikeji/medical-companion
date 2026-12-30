module Appointments
  class ReviewSettings
    class InvalidField < Catalog::Error
      attr_reader :field

      def initialize(field, message)
        @field = field
        super(message)
      end
    end

    def self.read(record)
      self::DEFAULTS.merge(record&.settings.to_h.slice(*self::DEFAULTS.keys))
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
          raise Catalog::Error, "设置已更新，请刷新后核对" unless version(record) == revision
          values_set = self::DEFAULTS.keys.index_with do |key|
            value = values[key]
            raise InvalidField.new(key, "请填写正整数") unless value.is_a?(String) && value.match?(/\A[1-9]\d{0,7}\z/)
            raise InvalidField.new(key, "截止时间超出可记录的日期范围") if (Time.current + (key == "submit_days" ? value.to_i.days : value.to_i.hours)).year > 9999
            raise InvalidField.new(key, "差评提醒请填写 1 至 5 星") if key == "low_stars" && value.to_i > 5
            value.to_i
          end
          before = read(record)
          next if before == values_set
          record ||= Setting.new(key: "reviews")
          record.update!(settings: record.settings.merge(values_set))
          Log.record!(actor: actor, category: "settings", target: record, action: self::ACTION, details: { before: before, after: values_set })
        end
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      raise Catalog::Error, "未保存，请刷新后核对原值"
    end
  end
end
