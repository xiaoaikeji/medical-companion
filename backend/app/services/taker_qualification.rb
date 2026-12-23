class TakerQualification < TakerChange
  class Invalid < StandardError; end

  def initialize(actor, record, item)
    super(actor, record)
    @item = item
    @skill = item.skill
  end

  def token
    ticket(:qualification, *versions)
  end

  def submit!(input)
    files = Array(input[:proofs]).compact_blank
    raise Invalid, "一次最多上传 #{TakerProof::MAX_FILES} 张图片" if files.size > TakerProof::MAX_FILES

    raise Conflict, STALE unless @item.submittable? && valid_ticket?(input[:token], :qualification, *versions)

    blobs = []
    expiry = parse_expiry(input[:expires_at])
    validate_materials!(files, expiry)
    if !@item.manual? && input[:effective] != "1"
      raise Invalid, "请确认材料已生效"
    end

    # Upload outside the write transaction. Recheck permissions, catalog and
    # submission versions after the upload, then link every file atomically.
    files.each { |file| blobs << TakerProof.new(file, @record.id, @skill.id).create_blob! }
    change!(input[:token]) do |admin|
      raise Conflict, STALE unless @item.submittable?
      validate_materials!(blobs, expiry)
      action = @item.submission_action
      @item.save! if @item.new_record?
      ids = blobs.map { |blob| @item.proofs_attachments.create!(blob: blob).id }
      decide!(admin, @item.manual? ? 0 : 1, ids, expiry, action)
    end
  rescue StandardError
    blobs&.each { |blob| blob.purge unless blob.attachments.exists? }
    raise
  end

  def review!(input)
    change!(input[:token]) do |admin|
      raise Conflict, STALE unless @item.reviewable?
      ids, expiry = if @item.renewing?
        [ @item.renewal_ids, Time.zone.parse(@item.renewal["expires_at"].to_s) ]
      else
        [ @item.proof_ids, @item.expires_at ]
      end
      case input[:decision]
      when "approve"
        raise Invalid, "请确认已核实本项能力且当前生效" unless input[:verified] == "1"
        ids.each { |id| TakerProof.read(@item, id) }
        validate_materials!(ids, expiry)
        decide!(admin, 1, ids, expiry, "approve")
      when "reject"
        reason = input[:reason].to_s.strip
        raise Invalid, "请填写驳回原因" if reason.empty?
        decide!(admin, 2, ids, expiry, "reject", reason)
      else
        raise Invalid, "请选择审核结果"
      end
    end
  end

  def read!(id, download:)
    authorized_transaction do |admin|
      @item = @record.taker_skills.lock.find_by!(skill_id: @skill.id)
      raise ActiveRecord::RecordNotFound unless (@item.proof_ids + @item.renewal_ids).include?(id)

      data = TakerProof.read(@item, id)
      log!(admin, download ? "download" : "preview")
      data
    end
  end

  private

  def versions = [ @skill.id, @skill.revision, @item.id, @item.updated_at&.iso8601(6) ]

  def change!(token)
    authorized_transaction do |admin|
      @skill.lock!
      @item = @record.taker_skills.lock.find_by(skill_id: @skill.id) || @record.taker_skills.build(skill: @skill)
      @item.skill = @skill
      raise Conflict, STALE unless @skill.enabled? && valid_ticket?(token, :qualification, *versions)

      yield admin
    end
  end

  def parse_expiry(raw)
    return if raw.blank?
    if raw.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d\z/) && Date.valid_date?(*raw.first(10).split("-").map(&:to_i))
      time = Time.zone.strptime(raw, "%Y-%m-%dT%H:%M")
      return time if time.strftime("%Y-%m-%dT%H:%M") == raw
    end
    raise Invalid, "请填写有效的到期时间"
  rescue ArgumentError
    raise Invalid, "请填写有效的到期时间"
  end

  def validate_materials!(proofs, expiry)
    raise Invalid, "请上传证明图片" if @item.needs_proof? && proofs.empty?
    raise Invalid, "请填写到期时间" if @item.needs_expiry? && !expiry
    raise Invalid, "证明已到期，请核对到期时间" if expiry && expiry <= Time.current
  end

  def decide!(admin, status, ids, expiry, action, reason = nil)
    renewing = @item.renewing?
    manual = action.in?(%w[approve reject])
    event = { "status" => status, "at" => Time.current.iso8601(6), "reason" => reason,
      "reviewer_id" => (admin.id if manual), "actor_id" => admin.id, "renewal" => renewing,
      "attachment_ids" => ids, "expires_at" => expiry&.iso8601 }.compact
    details = @item.details.merge("history" => @item.history + [ event ])
    if renewing
      details["renewal"] = event.merge("status" => %w[pending approved rejected].fetch(status))
    end
    if !renewing || status == 1
      @item.assign_attributes(status: status, expires_at: expiry)
      details.merge!("attachment_ids" => ids, "reviewed" => manual && status == 1)
    end
    @item.update!(details: details)
    log!(admin, action, !manual && status == 1 ? "免审通过" : TakerSkill::RESULTS.fetch(status))
  end

  def log!(admin, action, outcome = nil)
    Log.record!(actor: admin, category: "personnel", action: "taker.#{action}", target: @record,
      details: { skill_id: @skill.id, outcome: outcome }.compact)
  end
end
