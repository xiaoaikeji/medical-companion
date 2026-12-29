require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_worker"

class MiniProgramPeopleTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentSetup
  include AppointmentWorker

  setup do
    travel_to Time.zone.local(2027, 1, 5, 8, 0, 0)
    prepare_appointments
    @auth = auth
    @day = @at.to_date.iso8601
    @query = { service_id: @service.id, area_id: @area.id, hospital_id: @hospital.id, date: @day }
    @taker.update!(note: "到岗核对", audit: { reason: "内部审核意见" }, profile: @taker.profile.merge("address" => "芙蓉街五号"))
  end

  test "public advisory returns only inclusive start ranges and never reserves or writes" do
    before = @taker.attributes
    assert_equal expected([ [ "09:00", "11:00" ] ]), read
    assert_equal read, read(app: @apps.last, headers: auth(@apps.last))
    assert_equal before, @taker.reload.attributes
    assert_empty Order.all
    assert_empty Log.all
  end

  test "date exceptions, rest and a single exact start are distinct from an ineligible worker" do
    set_schedule("dates" => { @day => [] }, "weekly" => { @at.to_date.cwday.to_s => [ shift ] })
    assert_equal [], read["ranges"]
    set_schedule({})
    assert_equal [], read["ranges"]
    set_schedule("dates" => { @day => [ shift("07:30", "08:30") ] })
    assert_equal expected([ [ "07:30", "07:30" ] ]), read
    set_schedule("dates" => { @day => [ shift.merge("service_ids" => [ @service.id + 1 ]) ] })
    assert_empty read["ranges"]
  end

  test "cross midnight depends on next day's schedule and includes 23:59 as a possible start" do
    next_day = (@at.to_date + 1).iso8601
    set_schedule("dates" => { @day => [ shift("22:00", "24:00") ] })
    assert_equal expected([ [ "22:00", "23:00" ] ]), read
    set_schedule("dates" => { @day => [ shift("22:00", "24:00") ], next_day => [ shift("00:00", "01:00") ] })
    assert_equal expected([ [ "22:00", "23:59" ] ]), read
    assert_equal [ { "first" => "00:00", "last" => "00:00" } ], read(@query.merge(date: next_day))["ranges"]
  end

  test "advance time rounds upwards, last date is inclusive, dates outside published bounds cannot be queried" do
    today = Date.current.iso8601
    last = (Date.current + 20).iso8601
    set_schedule("dates" => { today => [ shift ], last => [ shift ] })
    @service.update!(rules: @service.rules.merge("advance_booking" => 60))
    travel 1.second
    assert_equal "09:01", read(@query.merge(date: today))["ranges"].first["first"]
    assert_equal "09:00", read(@query.merge(date: last))["ranges"].first["first"]
    conflict(@query.merge(date: Date.yesterday.iso8601))
    conflict(@query.merge(date: (Date.current + 21).iso8601))
    @settings.update!(settings: @settings.settings.except("max_days"))
    conflict
  end

  test "pending and approved leave suppress only affected starts and withdrawal restores them" do
    session = appointment_session(@apps.first, @worker)
    number = as_worker do
      Appointments::Leave.file!(session, key: "leave1", start_at: @at, end_at: @at + 30.minutes, reason: "参加培训")
    end
    limited = expected([ [ "09:00", "09:00" ], [ "10:30", "11:00" ] ])
    assert_equal limited, read
    row = @taker.reload.schedule.fetch("leaves").sole
    as_worker { Appointments::Leave.withdraw!(session, no: number, version: row.fetch("version")) }
    assert_equal expected([ [ "09:00", "11:00" ] ]), read
    set_schedule(@taker.reload.schedule.merge("leaves" => [ row.merge("status" => "approved") ]))
    assert_equal limited, read
    set_schedule(@taker.schedule.merge("leaves" => [ row.merge("status" => "rejected") ]))
    assert_equal expected([ [ "09:00", "11:00" ] ]), read
  end

  test "other app's actual booking hold and travel buffer remove time without exposing order facts" do
    set_schedule("dates" => { @day => [ shift("09:00", "13:00") ] })
    order = record(@b, "hold", requested_taker_id: @taker.id)
    assert_equal "held", order.details.dig("assignment", "hold", "status")
    previous = order.attributes
    assert_equal expected([ [ "11:10", "12:00" ] ]), read
    assert_equal previous, order.reload.attributes
    assert_equal 1, Order.count
  end

  test "selected skills are a single encoded list and all groups, expiry, opt-out and special authorization still apply" do
    a, b, c = %w[英语 日语 陪诊].map { |name| Skill.create!(kind: 1, enabled: true, name: name) }
    ability = @taker.taker_skills.create!(skill: a, status: 1)
    ServiceSkill.replace!(@service, [ [ a.id, b.id ], [ c.id ] ])
    @service.update!(rules: @service.rules.merge("no_skill_required" => false, "manual_approval_required" => true))
    not_public
    @taker.update!(audit: { approved_service_ids: [ @service.id ] })
    not_public
    @taker.taker_skills.create!(skill: c, status: 1)
    selected = [ c.id, a.id ]
    query = @query.merge(selected_skill_ids: selected.join(","))
    assert_equal expected([ [ "09:00", "11:00" ] ], selected), read(query)
    not_public(@query.merge(selected_skill_ids: b.id))
    not_public(@query.merge(selected_skill_ids: c.id + 100))
    ability.update!(expires_at: @at + 30.minutes)
    assert_equal expected([ [ "09:00", "09:30" ] ], selected), read(query)
    @taker.update!(profile: @taker.profile.merge("preferences" => { "excluded_service_ids" => [ @service.id ] }))
    not_public
    @taker.update!(profile: @taker.profile.except("preferences"), audit: @taker.audit.merge("blocked_service_ids" => [ @service.id ]))
    not_public
    @taker.update!(audit: { approved_service_ids: [ @service.id ] })
    a.update!(enabled: false)
    not_public(query)
  end

  test "self, deleted, disabled, unbound, pending, resting or other unavailable worker is not disclosed" do
    [ 0, 2, 3, 4 ].each do |status|
      @taker.update!(status: status)
      not_public
    end
    @taker.update!(status: 1, user: @buyer)
    not_public
    @taker.update!(user: nil)
    not_public
    @taker.update!(user: @worker, deleted_at: Time.current)
    not_public
    @taker.update!(deleted_at: nil)
    @worker.update!(status: "disabled")
    not_public
    not_public(@query, id: @taker.id + 500)
  end

  test "hospital, category, sale and project switches are enforced, including the booking directory" do
    invalid(@query.except(:hospital_id))
    @hospital.update!(enabled: false)
    not_public
    @hospital.update!(enabled: true)
    @settings.update!(settings: @settings.settings.merge("hospital_enabled" => false))
    not_public
    @settings.update!(settings: @settings.settings.merge("hospital_enabled" => true))
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    not_public
    @service.update!(rules: @service.rules.except("sale_closed"), enabled: false)
    not_public
    @service.update!(enabled: true)
    @category.update_columns(state: "disabled")
    not_public
  end

  test "campus location and home visits use the actual covered area even beneath an open city" do
    sub = Area.create!(parent: @area, name: "南湖", fullname: "南湖区", src: "jx", src_id: 2, enabled: false)
    other = Area.create!(name: "东湖", fullname: "东湖区", src: "jx", src_id: 3, enabled: true)
    @taker.update!(profile: @taker.profile.merge("area_ids" => [ sub.id ]))
    not_public
    @hospital.update!(area: sub)
    assert_equal expected([ [ "09:00", "11:00" ] ]), read
    not_public(@query.merge(area_id: other.id))
    @service.update!(location_type: "home")
    invalid(@query)
    home = @query.except(:hospital_id)
    not_public(home)
    output = read(home.merge(area_id: sub.id))
    assert_nil output["hospital_id"]
    assert_equal sub.id, output["area_id"]
    assert_equal [ { "first" => "09:00", "last" => "11:00" } ], output["ranges"]
    @area.update!(enabled: false)
    not_public(home.merge(area_id: sub.id))
  end

  test "legacy schedule or preferences cannot turn malformed periods, leave, or restrictions into openings" do
    [ nil, [], { "weekly" => { "8" => [] } }, { "dates" => { @day => [ nil ] } },
      { "dates" => { @day => [ shift("22:00", "02:00") ] } }, { "dates" => { @day => [ shift, shift ] } },
      { "dates" => { @day => [ shift.merge("service_ids" => []) ] } }, { "leaves" => [ nil ] },
      { "leaves" => [ { "status" => "pending", "start_at" => "09:00" } ] } ].each do |data|
      set_schedule(data)
      conflict
    end
    set_schedule("dates" => { @day => [ shift ] })
    @taker.update!(audit: { blocked_service_ids: [ @service.id.to_s ] })
    conflict
  end

  test "denies unknown, duplicate, malformed or untrusted query inputs, including patient and booking details" do
    @query.each_key { |key| invalid(@query.except(key)) }
    [ 0, -1, "01", "1.0", "1e2", " 1", 2**53, [ 1 ], "1,,2", "1,1", "1,", "" ].each do |value|
      invalid(@query.merge(service_id: value))
      invalid(@query.merge(selected_skill_ids: value))
    end
    [ "2027-02-29", "2027-1-6", "2027-01-06T00:00:00Z" ].each { |value| invalid(@query.merge(date: value)) }
    %i[patient_id user_id exclude_order_id orders requested_taker_id buyer_id address reason].each { |key| invalid(@query.merge(key => 1)) }
    get "#{path}?#{@query.to_query}&date=#{@day}", headers: @auth
    bad_query
    get path, params: @query, headers: @auth, env: { "RAW_POST_DATA" => '{"user_id":1}' }
    bad_query
  end

  test "missing, expired, revoked or wrong app session and disabled account or app are rejected" do
    get path, params: @query
    assert_response :unauthorized
    get path, params: @query, headers: auth(@apps.last)
    assert_response :unauthorized
    travel 31.days do
      get path, params: @query, headers: @auth
      assert_response :unauthorized
    end
    MiniProgramSession.new(@apps.first, @auth["Authorization"].delete_prefix("Bearer ")).revoke!
    get path, params: @query, headers: @auth
    assert_response :unauthorized
    @auth = auth
    @buyer.update!(status: "disabled")
    get path, params: @query, headers: @auth
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]
    @apps.first.update!(status: "disabled")
    get path, params: @query, headers: @auth
    assert_response :forbidden
    assert_equal "disabled", response.parsed_body["status"]
  end

  private

  def auth(app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: @buyer)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def shift(first = "09:00", last = "12:00") = { "start" => first, "end" => last }
  def set_schedule(data) = @taker.update!(profile: @taker.profile.merge("schedule" => data))
  def path(app = @apps.first, id = @taker.id) = "/api/apps/wechat/#{app.appid}/people/#{id}/availability"

  def expected(ranges, skills = [])
    { "id" => @taker.id, "nickname" => "小林", "area_id" => @area.id, "hospital_id" => @hospital.id, "service_id" => @service.id,
      "selected_skill_ids" => skills, "duration_minutes" => 60, "date" => @day,
      "ranges" => ranges.map { |first, last| { "first" => first, "last" => last } } }
  end

  def read(query = @query, app: @apps.first, headers: @auth)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      assert_no_queries_match(/FROM "patients"/i) { get path(app), params: query, headers: headers }
    end
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    response.parsed_body
  end

  def not_public(query = @query, id: @taker.id)
    get path(@apps.first, id), params: query, headers: @auth
    assert_response :not_found
    assert_empty response.body
  end

  def invalid(query)
    get path, params: query, headers: @auth
    bad_query
  end

  def bad_query
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
  end

  def conflict(query = @query)
    get path, params: query, headers: @auth
    assert_response :conflict
    assert_equal "availability_unavailable", response.parsed_body["code"]
  end
end
