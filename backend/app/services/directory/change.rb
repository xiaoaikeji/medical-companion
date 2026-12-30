module Directory
  # Each write locks actor -> grant -> booking -> target. The shared booking row
  # serializes opening/closing an area with selecting it as the current default.
  class Change
    class Denied < StandardError; end
    class Conflict < StandardError
      # The rejected setting, so its form can point at the field.
      attr_accessor :field
    end

    NOTICE_EVENTS = Appointments::BuyerNotice::LABELS.keys.to_h { |event| [ event.sub("appointment.", "notice_"), event ] }.freeze
    NOTICE_LABELS = NOTICE_EVENTS.transform_values { |event| Appointments::BuyerNotice::LABELS.fetch(event) }.freeze
    NOTIFICATION_KEYS = [ "material_lead", "booking_leads", *NOTICE_EVENTS.keys, *BuyerNoticeRules::FIELDS.keys ].freeze
    TRAVEL_LABELS = { "same_site_minutes" => "同一院区间隔", "other_site_minutes" => "不同地点间隔" }.freeze
    ACTIONS = TRAVEL_LABELS.merge(NOTICE_LABELS, BuyerNoticeRules::LABELS).merge("verify_mobile" => "下单时要求验证手机号", "reply_minutes" => "协调答复时限", "payment_minutes" => "付款时限", "accept_minutes" => "接单时限", "wait_minutes" => "失联等待时长", "complete_hours" => "自动完单时限", "material_minutes" => "材料补交时限", "material_lead" => "补交提醒提前量", "booking_leads" => "预约开始前提醒时间", "patient_limit" => "家庭档案上限", "area" => "地区", "hospital" => "院区", "default_area_id" => "默认地区", "hospital_enabled" => "医院列表", "max_days" => "最远可约天数").freeze
    LABELS = TRAVEL_LABELS.merge(NOTICE_LABELS).merge("verify_mobile" => "下单时要求验证手机号", "reply_minutes" => "协调答复时限", "payment_minutes" => "付款时限", "accept_minutes" => "接单时限", "wait_minutes" => "失联等待时长", "complete_hours" => "自动完单时限", "material_minutes" => "材料补交时限", "material_lead" => "补交提醒提前量", "booking_leads" => "预约开始前提醒时间", "patient_limit" => "家庭档案上限", "enabled" => "启用", "is_hot" => "热门", "sort" => "排序", "note" => "内部备注", "area_id" => "实际地区",
      "campus" => "院区名称", "address" => "地址", "latitude" => "纬度", "longitude" => "经度", "deleted_at" => "归档时间",
      "default_area_id" => "默认地区", "hospital_enabled" => "医院列表", "max_days" => "最远可约天数").freeze
    INVALID = "此配置已变化，请刷新后重新核对".freeze
    SETTING_KEYS = (%w[default_area_id hospital_enabled verify_mobile max_days reply_minutes payment_minutes accept_minutes wait_minutes complete_hours material_minutes material_lead booking_leads patient_limit] + Directory::TRAVEL.keys).freeze

    def self.manage?(access, admin)
      access.global? && admin.enabled? && admin.role.in?(%w[super_admin operator])
    end

    def self.history(kind, record)
      changes(kind, record.class, record.id)
    end

    def self.changes(kind, model, ids)
      Log.where(source: "admin", category: "settings", status: "success", action: "directory.#{kind}",
        actor_type: "Admin", target_type: model.name, target_id: ids)
    end

    def self.history_versions(record, kinds)
      return {} unless record.persisted?

      Log.directory_changes.where(target_type: "Setting", target_id: record.id, action: kinds.map { |kind| "directory.#{kind}" })
        .group(:action).maximum(:id)
    end

    def self.revisions(kind, rows, booking)
      return {} if rows.empty?

      latest = changes(kind, rows.first.class, rows.map(&:id)).group(:target_id).maximum(:id)
      rows.to_h { |row| [ row.id, revision(kind, row, booking, latest: latest) ] }
    end

    def self.revision(kind, record, booking, latest: nil)
      snapshot = values(kind, record)
      default = booking&.settings&.fetch("default_area_id", nil) == record.id if kind == "area"
      last = latest ? latest[record.id] : history(kind, record).maximum(:id) if record.persisted?
      Digest::SHA256.hexdigest([ kind, (record.id unless record.is_a?(Setting)), snapshot, default, last ].to_json)
    end

    def self.values(kind, record)
      case kind
      when "area" then record.slice("enabled", "is_hot", "sort", "note")
      when "hospital"
        record.slice("area_id", "address", "latitude", "longitude", "enabled", "sort", "note", "deleted_at").merge("campus" => record.name)
      when *Directory::TRAVEL.keys then { kind => record.settings.fetch(kind, Directory::TRAVEL.fetch(kind)) }
      when "payment_minutes", "accept_minutes" then { kind => record.settings.fetch(kind, 15) }
      when "complete_hours" then { kind => record.settings.fetch(kind, 24) }
      when "wait_minutes" then { kind => record.settings.fetch(kind, 30) }
      when "patient_limit" then { kind => Directory.patient_limit(record) }
      when *BuyerNoticeRules::FIELDS.keys then { kind => BuyerNoticeRules.stored(kind, record) }
      when "booking_leads"
        events = record.settings["events"]
        config = events[Appointments::BookingReminder::EVENT] if events.is_a?(Hash)
        { kind => (config["lead_minutes"] if config.is_a?(Hash)) }
      when *NOTIFICATION_KEYS
        events = record.settings["events"]
        event = events[NOTICE_EVENTS.fetch(kind, Appointments::Materials::REMINDER)] if events.is_a?(Hash)
        config = event.is_a?(Hash) ? event : {}
        { kind => kind == "material_lead" ? config["lead_minutes"] : config["enabled"] == true }
      when "max_days", "verify_mobile", "reply_minutes", "material_minutes", "default_area_id" then { kind => record.settings[kind] }
      when "hospital_enabled" then { kind => record.settings[kind] == true }
      else raise ArgumentError
      end
    end

    def initialize(actor:, revision:)
      @actor = actor
      @revision = revision
    end

    def setting(kind, value)
      settings({ kind => { value: value, revision: @revision } }, confirm_close: true)
    end

    def settings(edits, confirm_close: false, system: false)
      raise ArgumentError unless (edits.keys - SETTING_KEYS - NOTIFICATION_KEYS).empty?

      write(create_booking: (edits.keys - NOTIFICATION_KEYS).any?) do
        raise Denied if system && !@actor.super_admin?
        # Version changes in untouched fields do not invalidate a save. Validate all
        # edited fields against the one locked row before recording any changes.
        if edits.keys.intersect?(NOTIFICATION_KEYS)
          Setting.insert_all([ { key: "notifications" } ], unique_by: :key)
          @notifications = Setting.lock.find_by!(key: "notifications")
        end
        edits.each { |kind, item| naming(kind) { verify!(kind, NOTIFICATION_KEYS.include?(kind) ? @notifications : @booking, item.fetch(:revision)) } }
        values = edits.to_h { |kind, item| [ kind, naming(kind) { setting_value(kind, item.fetch(:value)) } ] }
        if values["hospital_enabled"] == false && @booking.settings["hospital_enabled"] == true && !confirm_close
          naming("hospital_enabled") { raise Conflict, "关闭会影响所有小程序，请确认后再保存" }
        end
        values.each { |kind, value| naming(kind) { change_setting(kind, value) } }
      end
    end

    def area(id, attributes)
      write do
        validate_flags!(attributes, :enabled, :is_hot)
        record = Area.lock.find(id)
        verify!("area", record)
        previous = self.class.values("area", record)
        record.update!(attributes.slice(:enabled, :sort, :is_hot, :note))
        record_history("area", record, previous)
        if !record.enabled? && @booking.settings["default_area_id"] == record.id
          change_setting("default_area_id", nil)
        end
        record
      end
    end

    def hospital(id, attributes, action: "save", reason: nil)
      write do
        record = id ? Hospital.lock.find(id) : Hospital.new
        verify!("hospital", record) if id
        previous = id ? self.class.values("hospital", record) : {}
        if action.in?(%w[save status])
          raise Conflict, "已归档的院区请先恢复" if record.archived?
          if action == "status"
            validate_flags!(attributes, :enabled)
            record.enabled = attributes.fetch(:enabled)
          else
            assign_campus(record, attributes)
          end
          reason = nil
        else
          reason = reason.to_s.strip
          raise Conflict, "请填写 1 至 300 字操作原因" unless reason.size.between?(1, 300)
          transition(record, action)
        end
        record.save!
        record_history("hospital", record, previous, reason)
        record
      end
    end

    private

    def write(create_booking: true)
      ApplicationRecord.transaction(requires_new: true) do
        @actor = Admin.lock.find(@actor.id)
        Setting.lock.find_by(key: "admin_user_access:#{@actor.id}")
        allowed = Setting.uncached { self.class.manage?(Admins::UserAccess.new(@actor), @actor) }
        raise Denied unless allowed
        @booking = Setting.lock.find_by(key: "booking")
        if !@booking && create_booking
          Setting.insert_all([ { key: "booking" } ], unique_by: :key)
          @booking = Setting.lock.find_by!(key: "booking")
        end
        @booking ||= Setting.new(key: "booking", settings: {})
        yield
      end
    end

    def naming(kind)
      yield
    rescue Conflict => error
      error.field ||= kind
      raise
    end

    def verify!(kind, record, revision = @revision)
      revision = BuyerNoticeRules.revision(kind, @actor, revision) if BuyerNoticeRules::FIELDS.key?(kind)
      return if revision == self.class.revision(kind, record, @booking)
      raise Conflict, (ACTIONS.key?(kind) && record.is_a?(Setting) ? "#{ACTIONS.fetch(kind)}已变化，请刷新后重新核对" : INVALID)
    end

    def setting_value(kind, value)
      if BuyerNoticeRules::FIELDS.key?(kind)
        return value if BuyerNoticeRules.valid?(kind, value)

        raise Conflict, kind == BuyerNoticeRules::RETRY ? "请按重试顺序填写每次间隔的分钟数" : "请确认提醒是否重要"
      end
      if NOTICE_EVENTS.key?(kind)
        raise Conflict, "请选择#{NOTICE_LABELS.fetch(kind)}提醒的开启或关闭状态" unless %w[0 1].include?(value)
        return value == "1"
      end
      if Directory::TRAVEL.key?(kind)
        unless value.to_s.match?(/\A\d{1,10}\z/) && value.to_i < 2**31
          raise Conflict, "#{ACTIONS.fetch(kind)}必须是非负整数"
        end
        return value.to_i
      end
      if kind == "verify_mobile"
        raise Conflict, "请选择下单时是否要求验证手机号" unless value.in?(%w[0 1])
        return value == "1"
      end
      if kind == "booking_leads"
        parts = value.tr("，", ",").split(",", -1).map(&:strip) if value.is_a?(String)
        unless parts && parts.all? { |n| n.match?(/\A[1-9]\d{0,9}\z/) && n.to_i < 2**31 } &&
            Appointments::BookingReminder.valid_leads?(parts.map(&:to_i))
          raise Conflict, "请填写预约开始前的分钟数，用逗号分隔，不能重复或填零"
        end
        return parts.map(&:to_i).sort.reverse
      end
      return nil if kind.in?(%w[material_minutes material_lead]) && value == ""
      if kind.in?(%w[reply_minutes payment_minutes accept_minutes wait_minutes material_minutes material_lead])
        unless value.to_s.match?(/\A[1-9]\d{0,9}\z/) && value.to_i < 2**31
          raise Conflict, "#{ACTIONS.fetch(kind)}必须是正整数，最多 2147483647 分钟"
        end
        return value.to_i
      end
      if kind == "complete_hours"
        raise Conflict, "自动完单时限必须是正整数小时" unless value.to_s.match?(/\A[1-9]\d{0,4}\z/)
        return value.to_i
      end
      if kind == "patient_limit"
        unless value.to_s.match?(/\A[1-9]\d{0,9}\z/) && value.to_i < 2**31
          raise Conflict, "家庭档案上限必须是正整数，最多 2147483647 份"
        end
        return value.to_i
      end
      if kind == "max_days"
        raise Conflict, "最远可约天数必须是正整数" unless value.match?(/\A[1-9]\d{0,4}\z/)
        return value.to_i
      end
      if kind == "default_area_id"
        return nil if value == ""

        Area.opened.lock.find_by(id: Directory.id(value))&.id || raise(Conflict, "默认地区必须是已开放的入口")
      else
        raise Conflict, "请选择医院列表状态" unless value.in?(%w[0 1])
        value == "1"
      end
    end

    def change_notice_rule(kind, value)
      previous = self.class.values(kind, @notifications)
      last = self.class.history(kind, @notifications).order(id: :desc).first
      if BuyerNoticeRules.published?(kind, previous[kind], last)
        return if previous[kind] == value
      elsif !previous[kind].nil?
        previous["unpublished"] = true
      end

      data = @notifications.settings
      field = BuyerNoticeRules::FIELDS.fetch(kind)
      updated = if kind == BuyerNoticeRules::RETRY
        data.merge(field => value)
      else
        data.merge("buyer_importance" => data.fetch("buyer_importance", {}).merge(field => value))
      end
      @notifications.update!(settings: updated)
      record_history(kind, @notifications, previous)
    end

    def change_setting(kind, value)
      return change_notice_rule(kind, value) if BuyerNoticeRules::FIELDS.key?(kind)

      if NOTIFICATION_KEYS.include?(kind)
        previous = self.class.values(kind, @notifications)
        if kind == "booking_leads"
          minutes = Appointments::BookingReminder.leads(@notifications)
          return if minutes == value
          previous = { kind => nil, "unpublished" => true } unless minutes
        else
          return if previous[kind] == value
        end
        events = @notifications.settings.fetch("events", {}).deep_dup
        name = kind == "booking_leads" ? Appointments::BookingReminder::EVENT : NOTICE_EVENTS.fetch(kind, Appointments::Materials::REMINDER)
        unless events.is_a?(Hash) && events.fetch(name, {}).is_a?(Hash)
          raise Conflict, "提醒配置异常，请先核实原配置"
        end
        event = events[name] ||= {}
        event[kind.in?(%w[material_lead booking_leads]) ? "lead_minutes" : "enabled"] = value
        @notifications.update!(settings: @notifications.settings.merge("events" => events))
        return record_history(kind, @notifications, previous)
      end
      previous = self.class.values(kind, @booking)
      return if previous[kind] == value
      @booking.update!(settings: @booking.settings.merge(kind => value))
      record_history(kind, @booking, previous)
    end

    def validate_flags!(attributes, *keys)
      keys.each do |key|
        next unless attributes.key?(key)
        raise Conflict, "选项无效，请重新选择" unless attributes[key].to_s.in?(%w[true false 1 0])
      end
    end

    def assign_campus(record, attributes)
      validate_flags!(attributes, :enabled)
      record.assign_attributes(attributes.slice(:name, :address, :sort, :enabled, :note))
      record.area = Area.find_by(id: Directory.id(attributes[:area_id]))
      position_error = CampusPosition.apply(record, attributes)
      needs_location = record.persisted? && record.will_save_change_to_area_id? && attributes[:location_confirmed] != "1"
      record.location_confirmed = !position_error && attributes[:location_confirmed] == "1"
      return unless position_error || needs_location

      record.valid?
      record.errors.add(:longitude, position_error) if position_error
      record.errors.add(:area, "更换地区后请重新核对地址与地图位置") if needs_location
      raise ActiveRecord::RecordInvalid.new(record)
    end

    def transition(record, action)
      case action
      when "archive"
        raise Conflict, "该院区已归档" if record.archived?
        reason = record.business_reference_reason
        raise Conflict, reason if reason
        record.assign_attributes(deleted_at: Time.current, enabled: false)
      when "restore"
        raise Conflict, "该院区没有归档" unless record.archived?
        record.assign_attributes(deleted_at: nil, enabled: false)
      else raise ArgumentError
      end
    end

    def record_history(kind, record, previous, reason = nil)
      current = self.class.values(kind, record)
      return if previous == current

      # Keep the boolean visible to the audit projection without exempting any
      # actual mobile number from parameter filtering.
      if kind == "verify_mobile"
        previous = { "verification_required" => previous[kind] }
        current = { "verification_required" => current[kind] }
      end
      last = self.class.history(kind, record).order(id: :desc).pick(:details)
      changes = { version: last.to_h.fetch("version", 0) + 1, effective_at: Time.current.iso8601(6),
        before: previous, after: current, reason: reason, operator: @actor.username }.compact
      Log.record!(category: "settings", action: "directory.#{kind}", actor: @actor, target: record, details: changes)
    end
  end
end
