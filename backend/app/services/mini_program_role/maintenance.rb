class MiniProgramRole
  # Only existing qualifications on an admitted worker's own record.
  # The platform's reviewer, status and project grants are never inputs.
  class Maintenance
    class Changed < StandardError; end
    class Invalid < StandardError; end

    CHECKS = Skill::CHECKS.keys.freeze
    PREFERENCE = "taker.project_preference"
    PAGE = 20
    private_class_method :new

    def self.access(session, owner, role_version, writing: false)
      raise Patients::Denied unless session.is_a?(StaffSession)
      session.transaction do |user, proof|
        lock = writing ? "FOR UPDATE NOWAIT" : "FOR SHARE NOWAIT"
        person = Taker.live.where(user_id: user.id, status: [ 1, 4 ]).lock(lock).take!
        raise Patients::Denied unless user.id == owner && MiniProgramRole.current_worker?(proof, person)
        Category.synchronize!(shared: true)
        yield new(user, person, role_version, lock)
      end
    end

    def initialize(user, person, version, lock)
      @user, @person, @role_version, @lock = user, person, version, lock
    end

    def inspect = "#<MiniProgramRole::Maintenance>"

    def profile
      fields = @person.profile
      ids = [ @person.area_id, *@person.area_ids ]
      areas = Area.where(id: ids).index_by(&:id)
      raise Changed unless ids.uniq == ids && ids.all? { |id| positive?(id) && areas[id]&.fullname.present? }
      locations = ids.map { |id| { id: id, name: areas[id].fullname } }
      tags = fields.fetch("tags", [])
      raise Changed unless tags.is_a?(Array) && tags.all? { |value| text(value) } &&
        (fields["years"].nil? || (fields["years"].is_a?(Integer) && fields["years"].between?(0, 9_007_199_254_740_991)))
      display = { nickname: @person.nickname, title: text(fields["title"]), intro: text(fields["intro"]),
        years: fields["years"], tags: tags.uniq, area: locations.first, areas: locations.drop(1) }
      { revision: revision, profile: display, skills: items.map { |item| status(item) } }
    end

    def prepare(input, file)
      item, = validate!(input, file)
      TakerProof.new(file, @person.id, item.skill_id)
    end

    def submit!(input, blob)
      item, expiry = validate!(input, blob)
      action = item.submission_action
      renewing = item.renewing?
      pending = item.manual?
      ids = blob ? [ item.proofs_attachments.create!(blob: blob).id ] : []
      # TakerQualification.review! owns the actual manual decision. Its
      # actor_id is an administrator ID, so the worker is logged separately.
      event = { "status" => pending ? 0 : 1, "at" => Time.current.iso8601(6), "renewal" => renewing,
        "attachment_ids" => ids, "expires_at" => expiry&.iso8601 }.compact
      details = item.details.merge("history" => item.history + [ event ])
      details["renewal"] = event.merge("status" => pending ? "pending" : "approved") if renewing
      unless renewing && pending
        item.assign_attributes(status: event["status"], expires_at: expiry)
        details.merge!("attachment_ids" => ids, "reviewed" => false)
      end
      item.update!(details: details)
      record!("taker.#{action}", skill_id: item.skill_id, outcome: pending ? "待审核" : "免审通过")
      @items = nil
      after = profile
      saved = items.find { |entry| entry.id == item.id }
      raise Changed unless saved && saved.history.last == event && saved.pending? == pending && after[:revision] != input["revision"]
      after
    end

    def projects(before)
      rows = project_scope.order(id: :desc)
      rows = rows.where("services.id < ?", before) if before
      batch = rows.limit(PAGE + 1).to_a
      list = batch.take(PAGE).map { |service| project(service) }
      { items: list, next_before_id: (list.last[:id] if batch.length > PAGE) }
    end

    def set_preference!(id, accepting, revision)
      service = project_scope.find(id)
      before = project(service)
      raise Changed unless before[:can_change] && before[:revision] == revision && before[:accepting] != accepting
      settings = @person.profile.fetch("preferences", {})
      excluded = settings.fetch("excluded_service_ids", [])
      updated = accepting ? excluded - [ id ] : excluded | [ id ]
      @person.update!(profile: @person.profile.merge("preferences" => settings.merge("excluded_service_ids" => updated)))
      record!(PREFERENCE, service_id: id, before: before[:accepting], after: accepting)
      @last = nil
      @person.reload
      after = project(service)
      raise Changed unless after[:can_change] && after[:accepting] == accepting && after[:revision] != revision
      after
    end

    private

    def positive?(id) = id.is_a?(Integer) && id.between?(1, 9_007_199_254_740_991)
    def text(value) = (value.presence if value.is_a?(String))
    def configured?(item) = CHECKS.all? { |key| [ true, false ].include?(item.skill.rules[key]) }

    def items
      @items ||= begin
        records = TakerSkill.where(taker_id: @person.id).order(:skill_id).lock(@lock).preload(:skill, :proofs_attachments).to_a
        records.each do |item|
          raise Changed unless positive?(item.skill_id) && Skill::KINDS.key?(item.skill.kind) && item.skill.rules.is_a?(Hash) &&
            item.details.is_a?(Hash) && !item.details.key?("has_proof") && item.history.is_a?(Array) &&
            item.renewal.is_a?(Hash) && (item.renewal.empty? || TakerSkill::RENEWALS.key?(item.renewal["status"])) &&
            [ item.proof_ids, item.renewal_ids ].all? { |ids| ids.is_a?(Array) && ids.all? { |id| positive?(id) } }
        end
        records
      end
    end

    def status(item)
      allowed = configured?(item) && item.submittable?
      data = { id: item.skill_id, name: item.skill.name, kind: item.skill.kind, enabled: item.skill.enabled?,
        status: item.status, effective: configured?(item) && item.effective_at?(Time.current), expires_at: item.expires_at&.utc&.iso8601(3),
        renewal: item.renewal["status"], can_submit: allowed }
      data[:requirements] = item.skill.rules.slice(*CHECKS) if allowed
      if item.status == 2 || item.renewal["status"] == "rejected"
        event = item.history.last
        reason = text(event["reason"]) if event.is_a?(Hash) && event["status"] == 2
        data[:reason] = reason.strip if reason && !reason.match?(%r{://|/rails/|[[:cntrl:]]|(?:\d[ ()-]*){7}|\S+@\S+\.\S+}i)
      end
      data
    end

    def revision
      catalog = items.map do |item|
        [ item.id, item.skill_id, item.skill.kind, item.skill.name, item.skill.revision, item.skill.enabled?, item.skill.rules, item.status, item.expires_at,
          item.details, item.proofs_attachments.map(&:id).sort, configured?(item) && item.effective_at?(Time.current) ]
      end
      digest([ "skill", @person.nickname, @person.area_id, @person.area_ids, @person.profile.slice("title", "intro", "years", "tags"), catalog ])
    end

    def digest(values)
      state = [ @role_version, @person.id, @user.id, @person.staff_epoch, @person.status, @person.updated_at.iso8601(6), values ]
      key = Rails.application.key_generator.generate_key("staff maintenance revision v1", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, state.to_json)
    end

    def validate!(input, proof)
      raise Changed unless input["revision"] == revision
      item = items.find { |entry| entry.skill_id == input["skill_id"] }
      raise Patients::Denied unless item
      raise Changed unless configured?(item) && item.submittable?
      expiry = expiration(input["expires_at"]) if input.key?("expires_at")
      raise Invalid if (item.needs_proof? && !proof) || (item.needs_expiry? && !expiry)
      raise Invalid unless item.manual? ? !input.key?("effective") : input["effective"] == true
      [ item, expiry ]
    end

    def expiration(raw)
      raise Invalid unless raw.is_a?(String) && /\A\d{4}-\d\d-\d\dT\d\d:\d\d:00\.000Z\z/.match?(raw)
      time = Time.iso8601(raw)
      raise Invalid unless time.utc.iso8601(3) == raw && time > Time.current
      time
    rescue ArgumentError
      raise Invalid
    end

    def project_scope
      preferences = @person.profile.fetch("preferences", {})
      raise Changed unless preferences.is_a?(Hash)
      [ preferences.fetch("excluded_service_ids", []), @person.audit.fetch("blocked_service_ids", []),
        @person.audit.fetch("approved_service_ids", []) ].each do |ids|
        raise Changed unless ids.is_a?(Array) && ids.uniq == ids && ids.all? { |id| positive?(id) }
      end
      tree = Catalog.tree("service")
      ids = tree.rows.filter_map { |node| node.id if tree.ancestors(node.id).all?(&:active?) }
      Service.supplying.where(category_id: ids).where("duration > 0").preload(:service_skills).lock("FOR SHARE NOWAIT")
    end

    def project(service)
      groups = service.service_skills.group_by(&:group_no).sort.map { |_, rows| rows.map(&:skill_id).sort }
      @eligibility ||= TakerEligibility.new(@person, account: @user, items: items.select { |item| configured?(item) })
      allowed = @eligibility.restrictions(service, groups: groups, accepted: true, skills: {}).empty?
      accepting = !@person.excluded?(service.id)
      blocked = @person.blocked?(service.id)
      @last ||= Log.where(source: "user", category: "personnel", action: PREFERENCE, target_type: "Taker", target_id: @person.id).maximum(:id) || 0
      signature = digest([ "preference", service.id, service.lock_version, groups, @last, blocked, accepting, allowed ])
      { id: service.id, name: service.name, state: service.state, accepting: accepting, blocked: blocked, can_change: allowed, revision: signature }
    end

    def record!(action, details)
      Log.record!(actor: @user, source: "user", category: "personnel", action: action, target: @person, details: details)
    end
  end
end
