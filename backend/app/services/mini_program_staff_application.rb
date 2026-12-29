# Reads the entry and maintains an existing application under the locked account.
# Applicant actions never use an administrator or grant a personnel role.
class MiniProgramStaffApplication
  class Changed < StandardError; end
  class Invalid < StandardError; end

  MAX = 9_007_199_254_740_991
  CHECKS = Skill::CHECKS.keys.freeze

  def initialize(user, identity, login, role_version)
    @user = user
    @context = [ identity.id, user.id, MiniProgramSession.session_digest(login, user), role_version ]
    rows = Taker.live.where(user_id: user.id).limit(2).lock("FOR UPDATE NOWAIT").to_a
    raise Changed if rows.size > 1
    @row = rows.first
  end

  def inspect = "#<MiniProgramStaffApplication>"

  def progress
    common = { status: @row&.status, can_enter: @row&.status.in?([ 1, 4 ]), can_apply: false, can_resubmit: false }
    unless @row
      entry, = first_entry
      if entry == "open" && (!Area.opened.exists? || !Skill.where(enabled: true).any? { |skill| offered?(skill) })
        entry = "catalog_unavailable"
      end
      return common.merge(entry: entry, can_apply: entry == "open")
    end
    raise Changed unless Taker::STATUSES.key?(@row.status)

    data = common.merge(entry: "existing", applied_at: @row.applied_at&.utc&.iso8601(3))
    return data unless self_service?
    ids = @row.area_ids
    raise Changed unless positive?(@row.area_id) && ids.is_a?(Array) && ids.uniq == ids &&
      ids.all? { |id| positive?(id) && id != @row.area_id }
    data[:reason] = reason(@row.audit["reason"]) if @row.status == 2
    data.merge(revision: revision, area_id: @row.area_id, area_ids: @row.area_ids,
      can_resubmit: @row.status == 2, skills: items.filter_map { |item| skill_progress(item) })
  end

  # A rejected application is explicitly returned to pending. The original
  # agreement, applicant, preference, qualification and review records remain.
  def resubmit!(input)
    verify!(input)
    raise Changed unless @row.status == 2
    fields = input.except("revision", "confirm")
    raise Invalid unless input["confirm"] == true && (fields.keys - %w[name phone area_id area_ids]).empty?
    %w[name phone].each do |key|
      next unless fields.key?(key)
      value = fields[key]
      raise Invalid unless value.is_a?(String) && value.present? && !value.include?("\0")
      @row[key] = value
    end
    change_area!(fields) if fields.key?("area_id") || fields.key?("area_ids")
    @row.update!(status: 0, audit: @row.audit.except("reason"))
    record!("reapply", before_status: 2, after_status: 0, fields: fields.keys)
  end

  def prepare(input, photo)
    item, = validate_skill!(input, photo)
    TakerProof.new(photo, @row.id, item.skill_id) if photo
  end

  def submit_skill!(input, blob)
    item, expiry = validate_skill!(input, blob)
    record_skill!(item, expiry, Array.wrap(blob))
  end

  private

  def first_entry
    return [ "existing", nil ] if @row
    return [ "archived", nil ] if Taker.where(user_id: @user.id).where.not(deleted_at: nil).exists?
    TakerAgreement.entry
  end

  def record_skill!(item, expiry, blobs)
    action = item.submission_action
    renewing = item.renewing?
    status = item.manual? ? 0 : 1
    item.save! unless item.persisted?
    ids = blobs.map { |blob| item.proofs_attachments.create!(blob: blob).id }
    # The admin timeline interprets actor_id as an administrator ID. Record
    # the applicant in the user audit, never in that administrator field.
    event = { "status" => status, "at" => Time.current.iso8601(6), "renewal" => renewing,
      "attachment_ids" => ids, "expires_at" => expiry&.iso8601 }.compact
    details = item.details.except("has_proof").merge("history" => item.history + [ event ])
    details["renewal"] = event.merge("status" => status.zero? ? "pending" : "approved") if renewing
    if !renewing || status == 1
      item.assign_attributes(status: status, expires_at: expiry)
      details.merge!("attachment_ids" => ids, "reviewed" => false)
    end
    item.update!(details: details)
    record!(action, skill_id: item.skill_id, outcome: status.zero? ? "待审核" : "免审通过")
  end

  def self_service?
    return false unless @row&.status.in?([ 0, 2 ]) && @row.applied_at && @row.applied_at <= Time.current
    version = @row.audit["agreement_version"]
    agreed = @row.audit["agreed_at"]
    version.is_a?(String) && version.present? && agreed.is_a?(String) &&
      agreed.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)\z/) &&
      Date.iso8601(agreed.first(10)) && Time.iso8601(agreed).to_i <= @row.applied_at.to_i
  rescue ArgumentError
    false
  end

  def verify!(input)
    raise Changed unless self_service? && input.fetch("revision") == revision
  end

  def items
    @items ||= begin
      saved = @row.taker_skills.order(:id).lock("FOR UPDATE NOWAIT").index_by(&:skill_id)
      catalog = Skill.where(enabled: true).or(Skill.where(id: saved.keys)).order(:id).lock("FOR SHARE NOWAIT")
      catalog.map do |skill|
        item = saved[skill.id] || TakerSkill.new(taker: @row, skill: skill)
        item.skill = skill
        raise Changed unless positive?(skill.id) && Skill::KINDS.key?(skill.kind) && skill.name.present? &&
          item.details.is_a?(Hash) && item.history.is_a?(Array) && item.renewal.is_a?(Hash) &&
          (item.renewal.empty? || TakerSkill::RENEWALS.key?(item.renewal["status"]))
        raise Changed unless item.proof_ids.is_a?(Array) && item.proof_ids.all? { |id| positive?(id) } && !item.details.key?("has_proof")
        item
      end
    end
  end

  def revision
    # Bind the optimistic revision to this login and the full set of choices.
    # Never put the login, agreement, contact or evidence in a client token.
    catalog = items.map do |item|
      [ item.skill_id, item.skill.revision, item.skill.enabled?, item.skill.rules, item.id,
        item.updated_at&.iso8601(6), item.status, item.expires_at, item.details, submittable?(item) ]
    end
    state = [ @context, @row.id, @row.updated_at.iso8601(6), @row.status, @row.audit, @row.area_id, @row.area_ids, catalog ]
    key = Rails.application.key_generator.generate_key("onboarding revision v1", 32)
    OpenSSL::HMAC.hexdigest("SHA256", key, state.to_json)
  end

  def submittable?(item)
    configured?(item.skill) && item.submittable?
  end

  def offered?(skill)
    positive?(skill.id) && skill.name.present? && Skill::KINDS.key?(skill.kind) && configured?(skill)
  end

  def configured?(skill)
    rules = skill.rules
    rules.is_a?(Hash) && CHECKS.all? { |key| [ true, false ].include?(rules[key]) }
  end

  def skill_progress(item)
    allowed = submittable?(item)
    return unless item.persisted? || allowed
    data = { id: item.skill_id, name: item.skill.name, kind: item.skill.kind,
      status: (item.status if item.persisted?), enabled: item.skill.enabled?, can_submit: allowed,
      effective: item.persisted? && configured?(item.skill) && item.effective_at?(Time.current),
      expires_at: item.expires_at&.utc&.iso8601(3), renewal: item.renewal["status"] }
    data[:requirements] = item.skill.rules.slice(*CHECKS) if allowed
    if item.status == 2 || item.renewal["status"] == "rejected"
      event = item.history.last
      data[:reason] = reason(event["reason"]) if event.is_a?(Hash) && event["status"] == 2
    end
    data
  end

  def reason(value)
    return unless value.is_a?(String) && value.present?
    return if value.match?(%r{://|/rails/|[\x00-\x1f]|(?:\d[ ()-]*){7}|\S+@\S+\.\S+}i)
    value.strip
  end

  def validate_skill!(input, proof)
    verify!(input)
    raise Invalid unless (input.keys - %w[revision skill_id expires_at]).empty? && positive?(input["skill_id"])
    item = items.find { |entry| entry.skill_id == input["skill_id"] }
    raise Changed unless item && submittable?(item)
    expiry = expiration(input["expires_at"]) if input.key?("expires_at")
    raise Invalid if (item.needs_proof? && !proof) || (item.needs_expiry? && !expiry)
    [ item, expiry ]
  end

  def expiration(value)
    raise Invalid unless value.is_a?(String) && value.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:00\.000Z\z/)
    time = Time.iso8601(value)
    raise Invalid unless time.utc.iso8601(3) == value && time > Time.current
    time
  rescue ArgumentError
    raise Invalid
  end

  def positive?(value) = value.is_a?(Integer) && value.between?(1, MAX)

  def change_area!(fields)
    main, selected = fields.values_at("area_id", "area_ids")
    raise Invalid unless positive?(main) && selected.is_a?(Array) && selected.uniq == selected &&
      selected.all? { |value| positive?(value) && value != main }
    Area.connection.execute("LOCK TABLE areas IN SHARE MODE NOWAIT")
    raise Invalid unless Area.opened.where(id: selected + [ main ]).count == selected.size + 1
    @row.area_id = main
    @row.profile = @row.profile.merge("area_ids" => selected)
    # Taker#check_range validates the subtree under the current primary area.
  end

  def record!(action, details)
    Log.record!(actor: @user, source: "user", category: "personnel", action: "taker.#{action}", target: @row, details: details)
  end
end
