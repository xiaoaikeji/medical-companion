module Directory
  # Eligibility here describes the catalog, not an available appointment.
  # The actual address, time, selected skills and conflicts are checked separately.
  class PeopleCatalog
    PAGE_SIZE = ServiceCatalog::PAGE_SIZE
    Candidate = Data.define(:person, :skills, :services)

    def initialize(area, buyer)
      @area, @buyer = area, buyer
      @catalog = ServiceCatalog.new(area, cover_url: nil)
    end

    def list(skill_id, before_id)
      scope = people
      if skill_id
        scope = scope.where(id: TakerSkill.where(skill_id: skill_id, status: 1).select(:taker_id))
      end
      rows = []
      cursor = before_id
      # Filter effective qualifications and projects before determining the cursor.
      while rows.size <= PAGE_SIZE
        batch = cursor ? scope.where("takers.id < ?", cursor) : scope
        records = batch.limit(PAGE_SIZE + 1).to_a
        rows.concat(candidates(records, skill_id))
        break if records.size <= PAGE_SIZE
        cursor = records.last.id
      end
      items = summaries(rows.first(PAGE_SIZE))
      { area_id: @area.id, skill_id: skill_id, items: items, next_before_id: (items.last[:id] if rows.size > PAGE_SIZE) }
    end

    def detail(id, before_id, app: nil)
      row = candidates(people.where(id: id).to_a).first || raise(ActiveRecord::RecordNotFound)
      days = Directory.booking.settings["max_days"]
      summaries([ row ]).first.merge(area_id: @area.id, area_name: @area.fullname,
        intro: text(row.person.profile["intro"]), max_days: (days if days.is_a?(Integer) && days.positive?),
        services: row.services.map { |service| ServiceCatalog.selection(service) }, reviews: review_page(row.person, before_id, app))
    end

    def review_photo(id, review_id, app:, version:, position:)
      person = candidates(people.where(id: id).to_a).first&.person || raise(ActiveRecord::RecordNotFound)
      row = published([ id ]).where(id: review_id, version: version, orders: { app_id: app.id, area_id: @area.id })
        .lock("FOR SHARE OF orders, reviews NOWAIT").take!
      PublicReviewPhoto.new(row, person, @area, app).read!(position)
    end

    def cards(ids) = summaries(candidates(people.where(id: ids).to_a))

    private

    def people
      Taker.covering(@area).joins(:user).where(status: 1, users: { status: "active" }).where.not(user_id: @buyer.id)
        .select(:id, :user_id, :status, :deleted_at, :nickname, :audit, Arel.sql("takers.profile - 'schedule' AS profile"))
        .order(id: :desc).lock("FOR SHARE NOWAIT").preload(taker_skills: [ :skill, :proofs_attachments ])
    end

    def projects
      @projects ||= begin
        rows = @catalog.offerings.order(:sort, :id).preload(:service_skills).to_a
        rows.to_h do |row|
          groups = row.service_skills.group_by(&:group_no).values.map { |items| items.map(&:skill_id) }
          [ row, groups ]
        end
      end
    end

    def candidates(records, skill_id = nil)
      accounts = User.select(:id, :status).where(id: records.map(&:user_id)).index_by(&:id)
      now = Time.current
      records.filter_map do |person|
        next unless person.nickname.present? && valid_preferences?(person)
        eligibility = TakerEligibility.new(person, items: person.taker_skills, account: accounts[person.user_id], at: now)
        next if eligibility.identity_issues(buyer_id: @buyer.id).any?
        next if skill_id && !eligibility.effective_ids.include?(skill_id)

        services = projects.filter_map do |service, groups|
          finish = now + (service.rules.fetch("advance_booking", 0) + service.duration).minutes
          service if eligibility.restrictions(service, groups: groups, finish: finish, skills: {}).empty?
        end
        next if services.empty?

        skills = person.taker_skills.select { |item| eligibility.effective_ids.include?(item.skill_id) }
        Candidate.new(person, skills.sort_by(&:skill_id), services)
      end
    end

    def valid_preferences?(person)
      preferences = person.profile.fetch("preferences", {})
      return false unless preferences.is_a?(Hash)
      [ person.audit.fetch("approved_service_ids", []), person.audit.fetch("blocked_service_ids", []),
        preferences.fetch("excluded_service_ids", []) ].all? do |ids|
        ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) && Directory.id(id) }
      end
    end

    def summaries(rows)
      ids = rows.map { |row| row.person.id }
      favorites = Favorite.where(user_id: @buyer.id, taker_id: ids).pluck(:taker_id)
      scores = published(ids).group("reviews.taker_id").pluck("reviews.taker_id", Arel.sql("AVG(rating)"), Arel.sql("COUNT(*)"))
        .index_by(&:first)
      rows.map do |row|
        person = row.person
        profile = person.profile
        _, rating, count = scores[person.id]
        { id: person.id, nickname: person.nickname, title: text(profile["title"]),
          years: (profile["years"] if profile["years"].is_a?(Integer) && profile["years"] >= 0),
          tags: (profile["tags"].is_a?(Array) ? profile["tags"].filter_map { |tag| text(tag) }.uniq : []),
          skills: row.skills.map { |item| skill_card(item) }, price_cents: row.services.map(&:price).min,
          rating: rating&.round(2)&.to_f, review_count: count || 0, favorite: favorites.include?(person.id) }
      end
    end

    def text(value) = (value.presence if value.is_a?(String))

    def skill_card(item)
      { id: item.skill_id, name: item.skill.name, kind: item.skill.kind, verified: item.details["reviewed"] == true }
    end

    # Match both aggregates and page content to the same approved, visible
    # revision. A stale review row must not disclose an older version.
    def published(ids)
      control = Review::CONTROL
      entry = "(#{control}->'history'->-1)"
      Review.published.joins(:order).where(taker_id: ids, orders: { status: "completed" }).where(<<~SQL.squish)
        (#{control}->'hidden' IS NULL OR #{control}->'hidden' = 'false'::jsonb)
        AND #{control}->'version' = to_jsonb(reviews.version)
        AND #{entry}->'version' = to_jsonb(reviews.version)
        AND #{entry}->'result' = '1'::jsonb
        AND #{entry}->'rating' = to_jsonb(reviews.rating)
        AND #{entry}->>'content' IS NOT DISTINCT FROM reviews.content
      SQL
    end

    def review_page(person, before_id, app)
      scope = published([ person.id ]).order("reviews.id DESC")
      scope = scope.where("reviews.id < ?", before_id) if before_id
      rows = scope.limit(PAGE_SIZE + 1).lock("FOR SHARE OF reviews NOWAIT").preload(:photos_attachments, order: :user).to_a
      items = rows.first(PAGE_SIZE).map do |row|
        item = { id: row.id, version: row.version, name: row.public_name, rating: row.rating, content: row.read(row.content, "text") }
        count = PublicReviewPhoto.new(row, person, @area, app).count
        item[:photo_count] = count if count.positive?
        item
      end
      { items: items, next_before_id: (items.last[:id] if rows.size > PAGE_SIZE) }
    end
  end
end
