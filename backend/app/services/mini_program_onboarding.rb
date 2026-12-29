# Only the owner's locked buyer session reaches this path. The existing
# application, its review and subsequent proof submissions stay independent.
class MiniProgramOnboarding < MiniProgramStaffApplication
  FIELDS = %w[revision confirmation agreement_version agree name phone area_id area_ids skills].freeze
  CHOICE = %w[skill_id expires_at photo_count].freeze

  def options
    # Catalog writers also take this lock before the operations setting.
    Category.synchronize!(shared: true)
    entry, @release = first_entry
    return { entry: entry, can_apply: false } unless @release
    load_catalog
    return { entry: "catalog_unavailable", can_apply: false } if @areas.empty? || @skills.empty?
    { entry: "open", can_apply: true, revision: @revision, agreement_version: @release.version,
      areas: @areas, skills: @skills.values.map { |skill| { id: skill.id, name: skill.name, kind: skill.kind,
        requirements: skill.rules.slice(*CHECKS) } }, max_photos: TakerProof::MAX_FILES }
  end

  def agreement(expected)
    if expected
      verify_options!(expected)
      release = @release
    else
      raise Changed unless @row&.applied_at && @row.audit["agreed_at"] == @row.applied_at.utc.iso8601(6)
      release = TakerAgreement.accepted(@row.audit)
      raise Changed unless release && Log.where(source: "user", category: "personnel", action: "taker.apply",
        status: "success", actor_type: "User", actor_id: @user.id, target_type: "Taker", target_id: @row.id)
        .where("details->>'version' = ? AND details->>'agreed_at' = ?", release.version, @row.audit["agreed_at"]).exists?
    end
    Log.record!(actor: @user, source: "user", category: "personnel", action: "taker.read_agreement",
      target: @row || @user, details: { version: release.version, accepted: expected.nil? })
    document = { version: release.version, body: release.body, published_at: release.published_at }
    expected ? document.merge(revision: @revision, confirmation: confirmation) :
      document.merge(agreed_at: @row.audit["agreed_at"])
  end

  # Allocate only a sequence value to bind restricted images. There is no
  # visible application while the request performs image processing.
  def prepare_application(input, photos)
    selections = validate_application!(input, photos.size)
    id = Taker.connection.select_value("SELECT nextval(pg_get_serial_sequence('takers', 'id'))")
    files = photos.each
    proofs = selections.flat_map do |skill, _, count|
      Array.new(count) { TakerProof.new(files.next, id, skill.id) }
    end
    [ id, proofs ]
  end

  def apply!(input, id, blobs)
    selections = validate_application!(input, blobs.size)
    now = Time.current.floor(6)
    @row = applicant(input)
    @row.id = id if id
    @row.update!(applied_at: now, audit: { agreement_version: @release.version,
      agreement_event: @release.event_id, agreement_sha256: @release.sha256, agreed_at: now.utc.iso8601(6) })
    files = blobs.each
    selections.each do |skill, expiry, count|
      item = @row.taker_skills.build(skill: skill)
      record_skill!(item, expiry, Array.new(count) { files.next })
    end
    record!("apply", version: @release.version, after_status: 0, agreed_at: now.utc.iso8601(6))
    { entry: "existing", status: 0, can_enter: false, applied_at: now.utc.iso8601(3), agreement_version: @release.version }
  end

  private

  def applicant(input)
    Taker.new(user: @user, status: 0, name: input["name"], phone: input["phone"],
      nickname: "服务人员#{SecureRandom.hex(4)}", area_id: input["area_id"], profile: { "area_ids" => input["area_ids"] })
  end

  def validate_application!(input, count)
    verify_options!(input.fetch("revision"))
    raise Invalid unless (input.keys - FIELDS).empty? && input["agree"] == true &&
      input["confirmation"].is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(input["confirmation"], confirmation) &&
      input["agreement_version"] == @release.version
    main, ids = input.values_at("area_id", "area_ids")
    raise Invalid unless positive?(main) && @areas.any? { |area| area[:id] == main } &&
      ids.is_a?(Array) && ids.uniq == ids && ids.all? { |id| positive?(id) && id != main } &&
      (ids - @areas.pluck(:id)).empty? && %w[name phone].all? { |field| input[field].is_a?(String) &&
        !input[field].match?(/[\x00-\x1f\x7f]/) } && applicant(input).valid?
    choices = input["skills"]
    raise Invalid unless choices.is_a?(Array) && choices.size.between?(1, @skills.size)
    seen = Set.new
    selected = choices.map do |choice|
      raise Invalid unless choice.is_a?(Hash) && (choice.keys - CHOICE).empty?
      id, size = choice.values_at("skill_id", "photo_count")
      raise Invalid unless positive?(id) && seen.add?(id) && @skills.key?(id) &&
        size.is_a?(Integer) && size.between?(0, TakerProof::MAX_FILES)
      expiry = expiration(choice["expires_at"]) if choice.key?("expires_at")
      skill = @skills.fetch(id)
      raise Invalid if (skill.rules["proof_required"] && size.zero?) || (skill.rules["expiry_required"] && !expiry)
      [ skill, expiry, size ]
    end
    raise Invalid unless selected.sum(&:last) == count
    selected
  end

  def verify_options!(expected)
    raise Changed unless options[:can_apply] && @revision == expected
  end

  def load_catalog
    Area.connection.execute("LOCK TABLE areas IN SHARE MODE NOWAIT")
    @skills = Skill.where(enabled: true).order(:sort, :id).lock("FOR SHARE NOWAIT").select { |skill| offered?(skill) }.index_by(&:id)
    opened = Area.opened.by_position.select(:id, :parent_id, :fullname, :updated_at).to_a
    parents = Area.pluck(:id, :parent_id).to_h
    active = opened.map(&:id).to_set
    @areas = opened.map do |area|
      raise Changed unless positive?(area.id) && area.fullname.present?
      seen = Set.new([ area.id ])
      parent_id = area.parent_id
      while parent_id
        raise Changed unless seen.add?(parent_id) && parents.key?(parent_id)
        parent_id = parents[parent_id]
      end
      { id: area.id, name: area.fullname, ancestors: (seen.delete(area.id) & active).to_a.reverse }
    end
    basis = [ @context, @release.event_id, @release.version, @release.sha256, @areas,
      opened.map { |area| area.updated_at.iso8601(6) },
      @skills.values.map { |skill| [ skill.id, skill.revision, skill.kind, skill.name, skill.rules ] } ]
    @revision = sign("options", basis)
  end

  def confirmation = sign("read", @revision)

  def sign(purpose, data)
    key = Rails.application.key_generator.generate_key("first staff application #{purpose} v1", 32)
    OpenSSL::HMAC.hexdigest("SHA256", key, data.to_json)
  end
end
