require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class MiniProgramPeopleCatalogTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival

  setup do
    travel_to Time.zone.local(2027, 1, 5, 8)
    prepare_appointments
    @auth = auth
    @query = { area_id: @area.id }
    @profile = "people/#{@taker.id}"
    @person_path = "#{@profile}/favorite"
    @service_path = "services/#{@service.id}/favorite"
    @taker.update!(profile: @taker.profile.merge("title" => "陪诊员", "years" => 0, "intro" => "熟悉门诊流程",
      "tags" => [ "细心" ], "address" => "内部地址", "avatar" => "私人图片"), note: "个人备注", audit: { reason: "审核意见" })
  end

  test "directory and profile whitelist approved fields with no patient, attachment or account data and never write" do
    skill = Skill.create!(kind: 1, enabled: true, name: "指路")
    @taker.taker_skills.create!(skill: skill, status: 1, details: { note: "内部材料" })
    card = { "id" => @taker.id, "nickname" => "小林", "title" => "陪诊员", "years" => 0, "tags" => [ "细心" ],
      "price_cents" => 18800, "review_count" => 0, "rating" => nil, "favorite" => false,
      "skills" => [ { "id" => skill.id, "name" => "指路", "kind" => 1, "verified" => false } ] }
    assert_equal({ "area_id" => @area.id, "skill_id" => nil, "items" => [ card ], "next_before_id" => nil }, read("people"))
    details = { "area_id" => @area.id, "area_name" => @area.fullname, "max_days" => 20, "intro" => "熟悉门诊流程",
      "services" => [ service_card ], "reviews" => { "items" => [], "next_before_id" => nil } }
    assert_equal card.merge(details), read(@profile)
    assert_equal card.merge(details), read(@profile, app: @apps.last, headers: auth(@buyer, @apps.last))
    assert_empty Favorite.all
    assert_empty Order.all
    assert_empty Log.all
    @settings.update!(settings: {})
    assert_nil read(@profile)["max_days"]
  end

  test "actual service price and eligibility reflect every group, expiration, personal preferences and authorization" do
    other = @service.dup
    other.update!(name: "备用服务", price: 3000, code: "another")
    assert_equal 3000, read("people")["items"].sole["price_cents"]
    skill = Skill.create!(kind: 2, enabled: true, name: "应急", rules: { review_required: true, expiry_required: true })
    second = Skill.create!(kind: 1, enabled: true, name: "陪同")
    optional = Skill.create!(kind: 1, enabled: true, name: "手语")
    ServiceSkill.replace!(other, [ [ second.id, optional.id ], [ skill.id ] ])
    other.update!(rules: other.rules.merge("no_skill_required" => false, "manual_approval_required" => true))
    grant = { "approved_service_ids" => [ other.id ] }
    @taker.update!(audit: grant)
    ability = @taker.taker_skills.create!(skill: skill, status: 1, expires_at: 3.days.from_now)
    assert_empty read(@profile)["skills"]
    ability.update!(details: { reviewed: true, credential: "内部凭据" })
    assert_equal [ { "id" => skill.id, "name" => "应急", "kind" => 2, "verified" => true } ], read(@profile)["skills"]
    assert_equal 18800, read(@profile)["price_cents"]
    @taker.taker_skills.create!(skill: optional, status: 1)
    assert_equal 3000, read(@profile)["price_cents"]
    @taker.update!(audit: {})
    assert_equal 18800, read(@profile)["price_cents"]
    @taker.update!(audit: grant.merge("blocked_service_ids" => [ other.id ]))
    assert_equal 18800, read(@profile)["price_cents"]
    @taker.update!(audit: grant, profile: { preferences: { excluded_service_ids: [ other.id ] } })
    assert_equal 18800, read(@profile)["price_cents"]
    @taker.update!(profile: {})
    ability.update!(expires_at: 30.minutes.from_now)
    assert_equal 18800, read(@profile)["price_cents"]
    ability.update!(expires_at: Time.current)
    assert_empty read("people", @query.merge(skill_id: skill.id))["items"]
    ability.update!(expires_at: 3.days.from_now)
    assert_equal 3000, read("people", @query.merge(skill_id: skill.id))["items"].sole["price_cents"]
    skill.update!(enabled: false)
    assert_empty read("people", @query.merge(skill_id: skill.id))["items"]
    assert_equal [ @service.id ], read(@profile)["services"].pluck("id")
  end

  test "eligibility failures, stale profiles and an unavailable project do not disclose the worker or allow new favorites" do
    [ 0, 2, 3, 4 ].each do |status|
      @taker.update!(status: status)
      hidden
    end
    @taker.update!(status: 1, user: @buyer)
    hidden
    @taker.update!(user: nil)
    hidden
    @taker.update!(user: @worker, deleted_at: Time.current)
    hidden
    @taker.update!(deleted_at: nil, profile: { preferences: { excluded_service_ids: [ @service.id.to_s ] } })
    hidden
    @taker.update!(profile: {})
    @worker.update!(status: "disabled")
    hidden
    @worker.update!(status: "active")
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    hidden
    @service.update!(rules: @service.rules.except("sale_closed"))
    @category.update_columns(state: "disabled")
    hidden
    assert_empty Favorite.all
  end

  test "regional filters follow the actual coverage and never substitute a different city" do
    south = Area.create!(parent: @area, src: "map", src_id: 2, name: "南区", fullname: "南区", enabled: true)
    @taker.update!(profile: @taker.profile.merge("area_ids" => [ south.id ]))
    hidden
    assert_equal "小林", read(@profile, { area_id: south.id })["nickname"]
    south.update!(enabled: false)
    get path("people"), headers: @auth, params: { area_id: south.id }
    assert_response :unprocessable_content
    assert_equal "area_unavailable", response.parsed_body["code"]
    @area.update!(enabled: false)
    submit(@service_path, true, status: :unprocessable_content)
    assert_empty Favorite.all
  end

  test "approved current review, edited pending text, hidden version and worker feedback are distinguished" do
    arrival_setup
    order = booked
    travel_to @at + 10.minutes
    confirmed(order)
    as_worker { verify(order, read_code(order)) }
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, order.id, **current(order.reload)) }
    Appointments::Completion.confirm!(@a, order.id, version: order.reload.lock_version)
    @buyer.update!(nickname: "青石巷")
    reviews = Appointments::Reviews
    reviews.submit!(@a, order.id, direction: 1, version: 0, key: "one", rating: 4)
    as_worker { reviews.submit!(@session, order.id, direction: 2, version: 0, key: "two", rating: 1) }
    row = Review.published.sole
    expected = { "id" => row.id, "rating" => 4, "name" => "青＊＊", "version" => 1, "content" => nil }
    assert_equal [ expected ], read(@profile).dig("reviews", "items")
    assert_equal [ 4, 1 ], read("people")["items"].sole.values_at("rating", "review_count")
    assert_empty read(@profile, @query.merge(before_id: row.id)).dig("reviews", "items")
    reviews.submit!(@b, order.id, direction: 1, version: 1, key: "edit", rating: 5, content: "很细心")
    assert_empty read(@profile).dig("reviews", "items")
    assert_nil read("people")["items"].sole["rating"]
    @buyer.update!(nickname: "微信12345")
    approve_text(row.id)
    assert_equal [ expected.merge("rating" => 5, "name" => "匿名用户", "version" => 2, "content" => "很细心") ],
      read(@profile).dig("reviews", "items")
    reviews.moderate!(@desk, order.id, review_id: row.id, order_version: order.reload.lock_version, version: 2,
      step: "hide", checked: "1", reason: "需要核实公开资料")
    assert_empty read(@profile).dig("reviews", "items")
    assert_equal [ nil, 0 ], read("people")["items"].sole.values_at("rating", "review_count")
  end

  test "favorites share only a verified account, have independent targets, and can be removed after delisting or area closure" do
    other = auth(@other)
    second = auth(@buyer, @apps.last)
    [ [ @person_path, "people", @taker.id ], [ @service_path, "services", @service.id ] ].each do |url, collection, id|
      assert_equal false, read(url)["favorite"]
      assert_equal({ "id" => id, "area_id" => @area.id, "favorite" => true }, submit(url, true))
      assert_no_difference("Favorite.count") { submit(url, true, headers: second, app: @apps.last) }
      assert_equal true, read(url, headers: second, app: @apps.last)["favorite"]
      assert_equal false, read(url, headers: other)["favorite"]
      assert_empty read("#{collection}/favorites", headers: other)["items"]
      submit(url, false, headers: other)
      assert_equal true, read(url)["favorite"]
    end
    assert_equal 2, Favorite.count
    assert_equal true, read(@profile)["favorite"]
    assert_equal true, read("people")["items"].sole["favorite"]
    assert_equal true, read("people/favorites")["items"].sole.dig("item", "favorite")
    assert_equal service_card, read("services/favorites")["items"].sole["item"]
    @taker.update!(status: 3)
    @service.update!(enabled: false)
    [ [ "people", @taker.id ], [ "services", @service.id ] ].each do |collection, id|
      assert_equal [ { "id" => id, "item" => nil } ], read("#{collection}/favorites")["items"]
      submit("#{collection}/#{id}/favorite", true, status: :not_found)
    end
    @area.update!(enabled: false)
    [ @person_path, @service_path ].each do |url|
      assert_equal true, read(url)["favorite"]
      2.times { assert_equal false, submit(url, false)["favorite"] }
      assert_equal false, read(url)["favorite"]
    end
    assert_empty Favorite.all
    @area.update!(enabled: true)
    @service.update!(enabled: true)
    assert_equal true, submit(@service_path, true)["favorite"]
  end

  test "paging filters before counting and keeps unavailable favorites removable" do
    skill = Skill.create!(name: "陪诊", kind: 1, enabled: true)
    people = 24.times.map do |index|
      person = @taker.dup
      person.update!(user: User.create!(platform: "wechat"), nickname: "同名")
      person.taker_skills.create!(skill: skill, status: 1, expires_at: (1.day.ago if index.in?([ 12, 16, 20 ])))
      Favorite.create!(user: @buyer, taker: person)
      person
    end
    eligible = people.reverse.pluck(:id) - people.values_at(12, 16, 20).pluck(:id)
    params = @query.merge(skill_id: skill.id)
    page = read("people", params)
    assert_equal eligible.first(20), page["items"].pluck("id")
    assert_equal eligible[19], page["next_before_id"]
    rest = read("people", params.merge(before_id: page["next_before_id"]))
    assert_equal eligible.last(1), rest["items"].pluck("id")
    assert_nil rest["next_before_id"]
    people.last.update!(status: 3)
    favorites = read("people/favorites")
    assert_nil favorites["items"].first["item"]
    assert_equal people.reverse.first(20).pluck(:id), favorites["items"].pluck("id")
    assert_equal people.reverse.last(4).pluck(:id),
      read("people/favorites", @query.merge(before_id: favorites["next_before_id"]))["items"].pluck("id")
  end

  test "exact inputs only, including duplicate keys, safe ids, JSON booleans and empty GET bodies" do
    [ "", "01", "-1", "1.0", "1e2", " 1", [ 1 ], 2**53 ].each do |bad|
      %i[area_id skill_id before_id].each do |key|
        get path("people"), headers: @auth, params: @query.merge(key => bad)
        assert_response :bad_request
      end
    end
    [ "people", @profile, @person_path, @service_path, "services/favorites" ].each do |url|
      get "#{path(url)}?area_id=1&area_id=2", headers: @auth
      assert_response :bad_request
      get path(url), headers: @auth, params: @query.merge(user_id: @buyer.id)
      assert_response :bad_request
      get path(url), headers: @auth, params: @query, env: { "RAW_POST_DATA" => "{}" }
      assert_response :bad_request
    end
    input = @query.merge(favorite: true)
    [ { area_id: @area.id.to_s }, { area_id: 2**53 }, { favorite: nil }, { favorite: 1 }, { favorite: "false" },
      { user_id: @buyer.id }, { collection: "services" }, { service_id: @service.id } ].each do |changes|
      post path(@person_path), params: input.merge(changes), headers: @auth, as: :json
      assert_response :bad_request
    end
    post path(@person_path), params: input, headers: @auth
    assert_response :bad_request
    post "#{path(@person_path)}?user_id=1", params: input, headers: @auth, as: :json
    assert_response :bad_request
    post path(@person_path), params: %({"area_id":#{@area.id},"favorite":false,"favorite":true}),
      headers: @auth.merge("CONTENT_TYPE" => "application/json")
    assert_response :bad_request
    assert_empty Favorite.all
  end

  test "wrong app, absent or revoked session, disabled binding, buyer or application cannot read or save" do
    denied(:unauthorized, {})
    denied(:unauthorized, auth(@buyer, @apps.last))
    MiniProgramSession.new(@apps.first, @auth["Authorization"].delete_prefix("Bearer ")).revoke!
    denied(:unauthorized)
    @auth = auth
    binding = UserApp.for_app(@apps.first).find_by!(user: @buyer)
    binding.update!(status: "disabled")
    denied(:forbidden)
    binding.update!(status: "active")
    @auth = auth
    @buyer.update!(status: "disabled")
    denied(:forbidden)
    @apps.first.update!(status: "disabled")
    denied(:forbidden)
    assert_empty Favorite.all
  end

  test "read-only demonstration cannot add or remove favorites" do
    submit(@person_path, true)
    previous = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "true"
    assert read(@person_path)["favorite"]
    submit(@person_path, false, status: :unprocessable_content)
    submit(@service_path, true, status: :unprocessable_content)
    assert_equal [ @taker.id, nil ], Favorite.sole.values_at(:taker_id, :service_id)
  ensure
    ENV["STARTER_DEMO_MODE"] = previous
  end

  test "database enforces one target and uniqueness independently of Rails validations" do
    account = User.create!(platform: "wechat")
    refute account.business_history?
    Favorite.create!(user: account, taker: @taker)
    assert account.business_history?
    [ {}, { service_id: @service.id, taker_id: @taker.id } ].each do |attributes|
      assert_raises(ActiveRecord::StatementInvalid) do
        Favorite.transaction(requires_new: true) { Favorite.insert!(attributes.merge(user_id: account.id)) }
      end
    end
    assert_raises(ActiveRecord::RecordNotUnique) do
      Favorite.transaction(requires_new: true) { Favorite.insert!({ user_id: account.id, taker_id: @taker.id }) }
    end
  end

  test "explicit successful displays count once per buyer target and event across apps" do
    event = "view_" + "a" * 24
    visits = Log.where(actor_type: "User", actor_id: @buyer.id, action: %w[service.view taker.view])
    service = "services/#{@service.id}/view"
    read(@profile)
    assert_empty visits
    other = auth(@buyer, @apps.last)
    [ [ @auth, @apps.first ], [ @auth, @apps.first ], [ other, @apps.last ] ].each do |headers, app|
      post path(service, app), params: @query.merge(event_id: event), headers: headers, as: :json
      assert_response :ok
      assert_equal({ "recorded" => true }, response.parsed_body)
    end
    assert_equal 1, visits.count
    post path("#{@profile}/view"), params: @query.merge(event_id: event), headers: @auth, as: :json
    assert_response :ok
    post path(service), params: @query.merge(event_id: event + "b"), headers: @auth, as: :json
    assert_response :ok
    assert_equal [ [ "Service", @service.id, "service.view", event ], [ "Taker", @taker.id, "taker.view", event ],
      [ "Service", @service.id, "service.view", event + "b" ] ], visits.order(:id).pluck(:target_type, :target_id, :action, :correlation_id)
    assert visits.reload.all? { |row| row.details.empty? && !row.user_agent && !row.ip_address }
    assert_empty Favorite.where(user_id: @buyer.id)
  end

  test "views require user identity current area visible target and a strict body" do
    url = path("#{@profile}/view")
    data = @query.merge(event_id: "view_" + "b" * 24)
    assert_no_difference -> { Log.where(action: %w[service.view taker.view]).count } do
      post url, params: data, as: :json
      assert_response :unauthorized
      post url, params: data, headers: @auth.merge("X-Role-Version" => "0" * 64), as: :json
      assert_response :conflict
      [ @query, data.merge(area_id: 0), data.merge(event_id: "姓名"), data.merge(note: "无关"),
        data.merge(area_id: @area.id.to_s), data.merge(event_id: data[:event_id] + "\n") ].each do |body|
        post url, params: body, headers: @auth, as: :json
        assert_response :bad_request
      end
      post url + "?x=1", params: data, headers: @auth, as: :json
      assert_response :bad_request
      post url, params: data.merge(area_id: 987654321), headers: @auth, as: :json
      assert_response :unprocessable_content
      @taker.update!(status: 3)
      post url, params: data, headers: @auth, as: :json
      assert_response :not_found
    end
  end

  test "logging failure rolls back the view without interrupting the catalog" do
    event = "view_" + "z" * 24
    original = Log.method(:record!)
    Log.define_singleton_method(:record!) do |**args|
      row = original.call(**args)
      raise "unavailable" if args[:action] == "taker.view"
      row
    end
    post path("#{@profile}/view"), params: @query.merge(event_id: event), headers: @auth, as: :json
    assert_response :service_unavailable
    assert_not Log.exists?(correlation_id: event)
    assert_equal @taker.id, read(@profile)["id"]
  ensure
    Log.define_singleton_method(:record!, original)
  end

  private

  def approve_text(id)
    scan = Appointments::ReviewDetection
    jobs = []
    client = Object.new
    client.define_singleton_method(:submit) { |**job| jobs << job }
    client.define_singleton_method(:verify) { |data| data }
    adapter = scan.singleton_class
    original = adapter.instance_method(:adapter)
    adapter.define_method(:adapter) { client }
    assert_equal 1, scan.dispatch(id)
    assert_equal :recorded, scan.receive!(jobs.sole.slice(:app_id, :ticket).merge(outcome: "pass", reference: "checked"))
  ensure
    adapter.define_method(:adapter, original)
    adapter.send(:private, :adapter)
  end

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(url, app = @apps.first) = "/api/apps/wechat/#{app.appid}/#{url}"

  def service_card
    { "id" => @service.id, "name" => "陪同问诊", "price_cents" => 18800, "duration_minutes" => 60,
      "advance_minutes" => 0, "location_type" => "hospital", "version" => @service.lock_version }
  end

  def read(url, query = @query, headers: @auth, app: @apps.first)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      assert_no_queries_match(/FROM "patients"/i) { get path(url, app), headers: headers, params: query }
    end
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    response.parsed_body
  end

  def submit(url, value, status: :ok, headers: @auth, app: @apps.first)
    post path(url, app), params: @query.merge(favorite: value), headers: headers, as: :json
    assert_response status
    response.parsed_body if response.successful?
  end

  def hidden
    assert_empty read("people")["items"]
    get path(@profile), headers: @auth, params: @query
    assert_response :not_found
    assert_empty response.body
    submit(@person_path, true, status: :not_found)
  end

  def denied(status, headers = @auth)
    [ "people", @profile, @person_path, "people/favorites", @service_path, "services/favorites" ].each do |url|
      get path(url), headers: headers, params: @query
      assert_response status
    end
    [ @person_path, @service_path ].each { |url| submit(url, true, headers: headers, status: status) }
  end
end
