class ServiceChange
  TEXT = %w[intro steps tags notice included excluded].freeze
  FIELDS = %i[name category_id legacy_code duration price original_price location_type recommend sort note state
              advance_booking overtime_minutes overtime_price position redeem per_yuan cap reward
              lock_version archive_reason reason acknowledge image remove_image] + ServiceCommission::FIELDS + TEXT.map(&:to_sym) + Service::FLAGS.map(&:to_sym)

  def initialize(record, actor, input)
    @record, @actor, @input = record, actor, input.to_h.with_indifferent_access
  end

  def save!(confirmation: nil, preview: false)
    # Keep uploads outside the catalog lock. A forecast never writes to storage.
    if !preview && @input[:image].present?
      raise MediaUpload::Invalid, "请分别选择更换或移除封面" if @input[:remove_image] == "1"

      MediaUpload.attach(@input[:image], as: :content_image) do |blob|
        # Finish metadata before attaching so a later analysis cannot bump the service version.
        blob.analyze unless blob.analyzed?
        persist!(confirmation, preview, blob)
      end
    else
      persist!(confirmation, preview)
    end
  end

  private

  def persist!(confirmation, preview, blob = nil)
    Service.transaction(requires_new: true) do
      admin = Admin.lock.find(@actor.id)
      PeizhenCatalog.lock_grant(admin)
      raise Catalog::Denied unless Catalog.access(admin, "service").include?(:manage)
      Category.synchronize!
      @record.lock! if @record.persisted?
      raise Catalog::Error, "项目已变化，请刷新核对" unless @record.lock_version.to_s == @input[:lock_version]
      before = @record.persisted? ? @record.attributes.slice(*Service::FIELDS) : {}
      prior = ServiceSkill.groups(@record)
      before["requirements"] = prior if @record.persisted?
      groups = @record.deleted_at ? prior : ServiceSkill.parse(@input[:requirements], prior: prior)
      @record.pending_requirements = groups
      apply!(admin)
      reason = Catalog.archive_reason!(@input[:archive_reason] || @input[:reason],
        was_archived: before["deleted_at"].present?, archived: @record.deleted_at.present?)
      @record.updated_at = Time.current if groups != prior
      cover_change = change_cover(blob) unless preview
      if cover_change
        # Version this edit once, including cover-only edits and removals.
        @record.updated_at_will_change!
        @record.updated_at = Time.current
        Service.no_touching { @record.save! }
      else
        @record.save!
      end
      ServiceSkill.replace!(@record, groups)
      if preview || @record.state == "selling" || (before.dig("rules", "commission") != @record.rules["commission"] && @record.state == "closed")
        basis = [ before["code"], @input[:lock_version], @input[:commission_revision], @record.price, @record.rules["commission"] ]
        subsidy = PeizhenForecast.check!(@record, admin, confirmation, preview: preview, reason: @input[:reason], basis: basis)
      end
      # Store only the reviewed numeric settings, never form tokens or request fields.
      earnings = [ before.dig("rules", "commission"), @record.rules["commission"] ].map do |rule|
        rule.is_a?(Hash) ? rule.slice(*ServiceCommission::KEYS) : {}
      end
      Log.record!(actor: admin, category: "catalog", action: "service.save", target: @record,
        details: { reason: reason || subsidy&.dig(:reason), version: @record.lock_version, before: before, subsidy: subsidy, cover_change: cover_change,
          earnings: (earnings if earnings.first != earnings.last),
          after: @record.attributes.slice(*Service::FIELDS).merge("requirements" => groups), effective_at: Time.current.iso8601(6) }.compact)
    end
  rescue Points::Error, Marketing::Error => error
    raise Catalog::Error, error.message
  end

  def change_cover(blob)
    return unless blob || @input[:remove_image] == "1"
    return if !blob && !@record.image.attached?

    action = blob ? (@record.image.attached? ? "replace" : "add") : "remove"
    @record.image = blob
    action
  end

  def apply!(admin)
    state = @input[:state]
    raise Catalog::Error, "请选择有效状态" unless Service::STATES.key?(state)
    if @record.deleted_at
      raise Catalog::Error, "恢复后请重新设置销售状态" unless state == "paused"
      @record.assign_attributes(deleted_at: nil, enabled: false, category_id: Directory.id(@input[:category_id]))
      return
    end
    if @record.persisted?
      if @record.duration != integer(:duration) && duration_in_use?
        raise Catalog::Error, "在售套餐、已购权益或未完成预约仍使用原时长。请先处理相关业务，或为新时长单独建立服务项目"
      end
      if state != "selling" && @record.offers.any? { |offer| offer.kind == "plan" }
        raise Catalog::Error, "请先到套餐方案停售包含该服务的在售方案，已售卡仍按原约定履约"
      end
      if state == "archived" && (@record.enabled? || @record.outstanding_cards.positive? || @record.offers.any? || in_flight?)
        raise Catalog::Error, "请先暂停服务并处理活动、余次和在途业务"
      end
    elsif state == "archived"
      raise Catalog::Error, "新建项目不能直接归档"
    elsif @input[:legacy_code].present?
      raise Catalog::Error, "原编号已经绑定或无待核对记录" unless PeizhenCatalog.unresolved.include?(@input[:legacy_code])
      @record.code = @input[:legacy_code]
    end
    @record.assign_attributes(@input.slice(:name, :location_type, :recommend, :note, :sort))
    @record.assign_attributes(category_id: Directory.id(@input[:category_id]), price: money(:price),
      original_price: money(:original_price), duration: integer(:duration), enabled: state.in?(%w[selling closed]),
      deleted_at: (Time.current if state == "archived"))
    @record.details = @record.details.merge(@input.slice(*TEXT).to_h)
      .merge("homepage" => { "position" => @input[:position].presence }.compact)
    @record.rules = @record.rules.except("skill_groups").merge(rules)
    ServiceCommission.apply!(@record, @input, admin)
  end

  def duration_in_use?
    @record.offers.any? { |offer| offer.kind == "plan" } ||
      @record.related_purchases.exists?(state: "reserved") || @record.outstanding_cards.positive? || in_flight?
  end

  def in_flight?
    return true if Order.unfinished.exists?(service_id: @record.id)

    events = MarketingEvent.where(kind: "checkout")
    events.where(action: "confirm").where("result->>'item' = ?", @record.code)
      .where.not(number: events.where(action: "complete").or(events.where(action: "settle").where("result->>'paid' = 'false'")).select(:number)).exists?
  end

  def integer(key)
    value = @input[key].presence
    return unless value
    raise Catalog::Error, "请填写有效的非负整数" unless value.to_s.match?(/\A\d{1,8}\z/)

    value.to_i
  end

  def money(key)
    Marketing::Configuration.cents(@input[key]) if @input[key].present?
  end

  def rules
    values = Service::FLAGS.to_h { |key| [ key, @input[key] == "1" ] }
    values["sale_closed"] = @input[:state] != "selling"
    values["advance_booking"] = integer(:advance_booking) || 0
    docs = Array(@input[:required_documents]).compact_blank
    raise Catalog::Error, "请核对资料类型" if (docs - %w[1 2]).any? || docs.uniq != docs
    values["required_documents"] = docs.map(&:to_i)
    values["overtime"] = nil
    if @input[:overtime_price].present? || @input[:overtime_minutes].present?
      minutes, cents = integer(:overtime_minutes), money(:overtime_price)
      raise Catalog::Error, "请同时填写加时分钟数和单价，且均须大于零" unless minutes&.positive? && cents&.positive?
      values["overtime"] = { "unit_minutes" => minutes, "unit_cents" => cents }
    end
    if Points.enabled?
      overrides = @input.slice(*Points::Settings::DEFAULTS.keys).compact_blank
      if overrides.fetch("redeem") { Points::Settings.current.effective["redeem"] }.in?([ "0", false ])
        previous = @record.rules.fetch("points", {})
        %w[per_yuan cap].each do |key|
          overrides[key] = previous[key] if !@input.key?(key) && previous.key?(key)
        end
      end
      values["points"] = Points::Settings.new(overrides).effective.slice(*overrides.keys)
    end
    values
  end
end
