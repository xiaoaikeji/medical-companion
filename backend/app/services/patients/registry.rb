module Patients
  class Registry
    class Stale < Conflict; end
    class UnverifiedDependencies < Denied; end

    class Confirmation < Conflict
      attr_reader :choices

      def initialize(message, choices)
        @choices = choices
        super(message)
      end
    end

    def initialize(session, orders: Appointments::PatientOrders.new, verification: nil)
      raise Denied unless session.is_a?(Session)

      @session, @orders, @verification = session, orders, verification
    end

    def list(archived: false)
      @session.transaction do |owner|
        scope = archived ? Patient.archived : Patient.active
        scope.where(user: owner).order(:id).map { |row| summary(row) }
      end
    end

    def create!(values, same_name: nil, replace_self: nil)
      @session.transaction do |owner|
        row = Patient.new(user: owner)
        assign(row, values)
        # An identity collision is a hard error even when both names match.
        validate!(row)
        existing = Patient.active.where(user: owner, name: row.name).order(:id).to_a
        unless existing.empty? || same_name == existing.map(&:id)
          raise Confirmation.new("已有同名档案，请选用原档案或确认另建", existing.map { |person| summary(person) })
        end
        replace!(owner, row, replace_self)
        save!(owner, row, "create")
      end
    end

    def update!(id, version:, values:, replace_self: nil, partial_profile: false)
      edit(id, version) do |owner, row|
        assign(row, values, partial_profile: partial_profile)
        validate!(row)
        replace!(owner, row, replace_self)
        changed = Patient::DOCUMENTS.select do |_type, field|
          row.will_save_change_to_attribute?(field) && row.attribute_in_database(field).present?
        end
        refresh = Patient::DOCUMENTS.values.any? { |field| row.will_save_change_to_attribute?(field) }
        result = save!(owner, row, "edit")
        OrderAccess.revoke_open!(@orders, row, changed.keys, owner) if changed.any?
        @orders.refresh_open!(patient: row) if refresh && @orders.respond_to?(:refresh_open!)
        result
      end
    end

    def archive!(id, version:, reason:)
      edit(id, version) do |owner, row|
        raise Conflict, "请选择删除原因" unless %w[unused duplicate mistake].include?(reason)
        raise UnverifiedDependencies, "暂时无法核对订单和套餐" unless @orders
        orders, plans = @orders.lock_dependencies!(patient: row)
        raise Conflict, "请先处理未完成订单" if orders == true
        raise Conflict, "请先处理绑定的有效套餐" if plans == true
        raise UnverifiedDependencies, "暂时无法核对订单和绑定权益" unless orders == false && plans == false

        row.deleted_at = Time.current
        save!(owner, row, "archive", reason)
      end
    end

    def restore!(id, version:, reason:, replace_self: nil)
      edit(id, version, archived: true) do |owner, row|
        raise Conflict, "请选择恢复原因" unless %w[needed mistake].include?(reason)

        raise Conflict, "本人标记已变化，请刷新后再操作" if replace_self && row.relationship != "本人"

        row.deleted_at = nil
        validate!(row)
        replace!(owner, row, replace_self)
        save!(owner, row, "restore", reason)
      end
    end

    # A future verifier must consume a fresh single-use WeChat proof bound
    # to this identity and request. The session itself is never that proof.
    def reveal!(id, type:, proof:)
      @session.transaction do |owner, identity|
        row = Patient.active.where(user: owner).lock.find(Directory.id(id))
        field = Patient::DOCUMENTS[type]
        raise Denied unless field && proof.present? && @verification
        raise Denied unless @verification.consume!(identity: identity, patient: row, type: type, proof: proof) == true

        value = row.public_send(field)
        raise Denied if value.blank?
        Audit.write!("read", owner, row, type: type, reason: "owner")
        value
      end
    end

    private

    def edit(id, version, archived: false)
      @session.transaction do |owner|
        scope = archived ? Patient.archived : Patient.active
        row = scope.where(user: owner).lock.find(Directory.id(id))
        raise Stale, "档案已变化，请刷新后再操作" unless row.lock_version == version

        yield owner, row
      end
    end

    # 编辑页只提交变更项。锁内按版本合并，保留未回传的电话和其它照护资料。
    def merge_profile(current, patch)
      raise Conflict, "请核对档案偏好" unless patch.is_a?(Hash) && (patch.keys - Patient::PROFILE).empty?

      current.merge(patch) do |field, old, value|
        field == "emergency_contact" && value.is_a?(Hash) ? old.merge(value) : value
      end.compact
    end

    def assign(row, values, partial_profile: false)
      raise Conflict, "请核对档案字段" unless values.is_a?(Hash)

      fields = values.stringify_keys
      raise Conflict, "请核对档案字段" unless (fields.keys - Audit::FIELDS.keys).empty?
      if partial_profile && fields.key?("profile")
        fields["profile"] = merge_profile(row.profile, fields["profile"])
      end
      fields["profile"] = {} if fields.key?("profile") && fields["profile"].nil?
      fields.each do |key, value|
        next if key == "profile" && value.is_a?(Hash)
        next if key != "profile" && (value.nil? || value.is_a?(String))
        next if (key == "birthday" && value.is_a?(Date)) || (key == "gender" && value.is_a?(Integer))

        raise Conflict, "请核对档案格式"
      end
      if fields["birthday"].present? && !fields["birthday"].to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        raise Conflict, "请核对出生日期"
      end
      if fields["gender"].present? && !fields["gender"].to_s.match?(/\A\d{1,4}\z/)
        raise Conflict, "请核对性别"
      end
      row.assign_attributes(fields)
      raise Conflict, "请核对出生日期" if fields["birthday"].present? && row.birthday.nil?
    end

    def validate!(row)
      raise Conflict, row.errors.full_messages.first unless row.valid?
    end

    def replace!(owner, row, confirmed)
      return unless row.relationship == "本人"

      old = Patient.active.where(user: owner, relationship: "本人").where.not(id: row.id).lock.first
      if old && confirmed != [ old.id, old.lock_version ]
        raise Confirmation.new("已标记本人，确认更换后会清除原标记", [ summary(old) ])
      end
      raise Conflict, "本人标记已变化，请刷新后再操作" if !old && confirmed
      return unless old

      old.update!(relationship: nil)
      Audit.write!("unmark", owner, old, fields: [ "relationship" ], reason: "replace")
    end

    def save!(owner, row, action, reason = nil)
      fields = row.changes.keys & Audit::FIELDS.keys
      if row.changed?
        row.save!
        Audit.write!(action, owner, row, fields: fields, reason: reason)
      end
      summary(row)
    end

    def summary(row)
      { id: row.id, version: row.lock_version, name: row.name, relationship: row.relationship,
        year: row.birthday&.year, phone_tail: (row.phone.last(4) if row.phone.to_s.length > 4),
        documents: Patient::DOCUMENTS.keys.to_h { |type| [ type, row.document_tail(type) ] } }
    end
  end
end
