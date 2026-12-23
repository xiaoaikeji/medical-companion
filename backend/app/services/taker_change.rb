class TakerChange
  class Denied < StandardError; end
  class Conflict < StandardError; end

  DECISIONS = { "taker.admit" => "通过入驻审核", "taker.decline" => "驳回入驻申请",
    "taker.reapply" => "重新提交入驻审核", "taker.suspend" => "停用服务人员", "taker.restore" => "恢复服务人员" }.freeze
  PROJECT_ACTIONS = { "taker.grant" => "专项授权", "taker.revoke" => "撤销授权",
    "taker.block" => "限制项目", "taker.unblock" => "解除限制" }.freeze
  ACTIONS = { "taker.create" => "新增服务人员", "taker.update" => "修改服务人员",
    "taker.bind" => "首次绑定本人账号", "taker.submit" => "登记技能资质", "taker.renew" => "提交续证",
    "taker.resubmit" => "补交技能资质", "taker.approve" => "通过技能资质", "taker.reject" => "驳回技能资质",
    "taker.preview" => "预览人员证明", "taker.download" => "下载人员证明" }.merge(DECISIONS, PROJECT_ACTIONS, "taker.schedule" => "调整人员排班").freeze
  FIELDS = { "name" => "姓名", "nickname" => "展示名称", "phone" => "联系电话", "gender" => "性别",
    "area_id" => "主地区", "area_ids" => "服务范围", "title" => "头衔", "years" => "从业年数",
    "tags" => "个人标签", "intro" => "个人介绍", "note" => "内部备注" }.freeze
  PROFILE = %w[title years intro tags area_ids].freeze
  STALE = "档案已变化或表单已失效，请重新打开后核对"

  def self.logs(admin, access)
    return Log.none unless Taker.manage?(admin, access)

    rows = Log.where(source: "admin", category: "personnel", actor_type: "Admin", target_type: "Taker", action: ACTIONS.keys)
    access.global_admin? ? rows : rows.where(actor_id: admin.id)
  end

  def initialize(actor, record)
    @actor = actor
    @record = record
  end

  # Keep the submission ID on the existing audit event. The actor lock serializes
  # retries without creating a uniqueness constraint on names or phone numbers.
  def token
    verifier.generate([ identity, SecureRandom.uuid ], purpose: :taker_form)
  end

  def authorized_transaction
    Taker.transaction(requires_new: true) do
      admin = Admin.lock.find(@actor.id)
      raise Denied unless Setting.lock.find_by(key: "admin_user_access:#{admin.id}")
      # The request may have cached its grant before waiting for the row lock.
      access = ApplicationRecord.uncached { Admins::UserAccess.new(admin) }
      raise Denied unless Taker.manage?(admin, access) &&
        [ admin.role, admin.session_version ] == [ @actor.role, @actor.session_version ]

      @record.lock! if @record.persisted?
      raise Conflict, STALE if @record.deleted_at
      ApplicationRecord.uncached { yield admin, access }
    end
  end

  def save!(input)
    authorized_transaction do |admin|
      expected, nonce = verifier.verified(input[:token].to_s, purpose: :taker_form)
      raise Conflict, STALE unless expected == identity && @record.deleted_at.nil?
      if Log.exists?(category: "personnel", actor_id: admin.id, correlation_id: nonce)
        raise Conflict, "此表单已保存，请返回列表核对。如需另建档案，请重新点击新增服务人员。"
      end

      # Serialize with the existing snapshot importer. Recheck the current tree.
      Area.connection.execute("LOCK TABLE areas IN SHARE MODE")
      creating = @record.new_record?
      before = creating ? {} : snapshot
      assign(input)
      after = snapshot
      changed = FIELDS.keys.select { |key| before[key] != after[key] }
      next if changed.empty?

      @record.save!
      Log.record!(actor: admin, category: "personnel", action: creating ? "taker.create" : "taker.update",
        target: @record, correlation_id: nonce, details: { fields: changed, version: @record.updated_at.iso8601(6),
          before: before.slice("area_id", "area_ids"), after: after.slice("area_id", "area_ids") })
    end
  end

  private

  def ticket(purpose, *versions)
    verifier.generate([ identity, *versions ], purpose: purpose)
  end

  def valid_ticket?(token, purpose, *versions)
    verifier.verified(token.to_s, purpose: purpose) == [ identity, *versions ]
  end

  def verifier = Rails.application.message_verifier("taker-change")
  def identity = [ @actor.id, @actor.role, @actor.session_version, @record.id, @record.updated_at&.iso8601(6) ]
  def snapshot = @record.attributes.slice(*FIELDS.keys).merge(@record.profile.slice(*PROFILE))

  def assign(input)
    @record.assign_attributes(input.slice(:name, :nickname, :phone, :note))
    @record.nickname ||= "陪诊员#{SecureRandom.hex(3).upcase}" if @record.new_record?
    @record.area_id = Directory.id(input[:area_id])
    @record.gender = input[:gender].presence if input.key?(:gender)
    ids = input.fetch(:area_ids, []).reject { |v| v == "" }.map { |v| Directory.id(v) }.uniq
    years = input[:years].to_s.strip
    profile = @record.profile.dup
    profile["area_ids"] = ids if ids.any? || profile.key?("area_ids") || @record.new_record?
    %i[title intro years tags].each do |field|
      next unless input.key?(field)

      value = input[field].to_s.strip
      if value.empty?
        profile.delete(field.to_s)
      else
        profile[field.to_s] = case field
        when :years then years.to_i
        when :tags then value.split(/[、,，]/).map(&:strip).compact_blank.uniq
        else value
        end
      end
    end
    @record.profile = profile
    @record.valid?
    if input[:area_ids].blank? || input[:range_parent] != input[:area_id]
      @record.errors.add(:area_ids, "主地区已变化，请清空或重新选择服务范围")
    end
    if input[:gender].present? && !GENDER_VALUES.include?(input[:gender])
      @record.errors.add(:gender, "请重新选择性别")
    end
    @record.errors.add(:years, "请填写非负整数") unless years.match?(/\A\d*\z/)
    raise ActiveRecord::RecordInvalid, @record if @record.errors.any?
  end

  GENDER_VALUES = Taker::GENDERS.keys.map(&:to_s).freeze
end
