require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramStaffTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @apps = %w[榕城陪诊 江南陪诊].map do |name|
      App.create!(provider: "wechat", status: "active", nickname: name, appid: "wx#{SecureRandom.hex(8)}")
    end
    @worker = User.create!(platform: "wechat", nickname: "秋月")
    @identity = identity(@worker)
    @auth = auth(@identity)
    area = Area.create!(src: SecureRandom.hex, src_id: 111, name: "西湖", fullname: "西湖区", enabled: true)
    @taker = Taker.create!(area: area, user: @worker, name: "林春风", nickname: "小林", phone: "13900000222", status: 1,
      profile: { address: "梅花路三号", documents: [ "资质原件" ] }, audit: { result: "审核意见" }, note: "内部核对记录")
    @day = "2027-01-06"
    @week = Date.iso8601(@day).cwday.to_s
    @slot = { "start" => "08:30", "end" => "12:00" }
  end

  test "only the bound live worker sees progress and only approved workers see a nickname and schedule" do
    [ 0, 1, 2, 3, 4 ].each do |status|
      @taker.update!(status: status)
      eligible = [ 1, 4 ].include?(status)
      assert_equal({ "status" => status, "can_enter" => eligible, "nickname" => eligible ? "小林" : nil }, read_action("profile"))
      eligible ? assert_day("none", "unset") : unavailable
    end
    @taker.update!(deleted_at: Time.current)
    unbound
    @taker.update!(deleted_at: nil, user: nil)
    unbound
  end

  test "the same user has independent app sessions and another account never sees that user's schedule" do
    other = User.create!(platform: "wechat", nickname: @worker.nickname)
    other_auth = auth(identity(other))
    second = auth(identity(@worker, @apps.last))
    set_schedule("dates" => { @day => [ @slot ] })
    assert_equal read_action("profile"), read_action("profile", app: @apps.last, headers: second)
    assert_equal read_action("schedule", date_query), read_action("schedule", date_query, app: @apps.last, headers: second)
    unbound(other_auth)
    @taker.update!(user: other)
    unbound
    assert_equal "小林", read_action("profile", headers: other_auth)["nickname"]
  end

  test "resting staff can read adjacent shifts, limited services, midnight splits and the next day" do
    @taker.update!(status: 4)
    evening = { "start" => "22:00", "end" => "24:00" }
    work = @slot.merge("service_ids" => [ 4, 9 ])
    follow = { "start" => "12:00", "end" => "13:00" }
    next_day = "2027-01-07"
    early = { "start" => "00:00", "end" => "02:30", "service_ids" => [ 9 ] }
    set_schedule("weekly" => { @week => [ work, follow, evening ] }, "dates" => { next_day => [ early ] })
    assert_day("weekly", "scheduled", [ work, all(follow), all(evening) ])
    assert_day("date", "scheduled", [ early ], next_day)
    assert_day("none", "unset", [], "2027-01-08")
  end

  test "date overrides the entire weekly schedule even for rest and a missing entry stays unset" do
    set_schedule("weekly" => { @week => [] })
    assert_day("weekly", "rest")
    set_schedule("weekly" => { @week => [] }, "dates" => { @day => [ @slot ] })
    assert_day("date", "scheduled", [ all(@slot) ])
    set_schedule("weekly" => { @week => [ @slot ] }, "dates" => { @day => [] })
    assert_day("date", "rest")
    set_schedule("weekly" => { @week => [ @slot ] }, "dates" => {})
    assert_day("weekly", "scheduled", [ all(@slot) ])
    set_schedule({})
    assert_day("none", "unset")
    assert_day("none", "unset", [], "2028-02-29")
  end

  test "leave history is separate from the roster and never disclosed in a shift" do
    leave = { "no" => "261201000001", "status" => "approved", "user_id" => @worker.id,
      "start_at" => "#{@day}T09:00:00+08:00", "end_at" => "#{@day}T11:30:00+08:00",
      "reason" => "个人事务", "items" => [ { "id" => 123 } ], "history" => [ { "note" => "内部意见" } ] }
    roster = { "leaves" => [ leave ] }
    set_schedule(roster)
    assert_day("none", "unset")
    set_schedule(roster.merge("weekly" => { @week => [ @slot ] }))
    assert_day("weekly", "scheduled", [ all(@slot) ])
    set_schedule(@taker.schedule.merge("dates" => { @day => [] }))
    assert_day("date", "rest")
    assert_equal [ leave ], @taker.reload.schedule.fetch("leaves")
  end

  test "both reads are no store, do not change identity and lock only necessary staff columns" do
    queries = []
    listener = ->(*args) { queries << args.last[:sql] }
    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
      read_action("profile")
      assert_day("none", "unset")
    end
    workers = queries.grep(/FROM "takers"/)
    assert_equal 2, workers.size
    workers.each do |sql|
      assert_match(/FOR SHARE NOWAIT/, sql)
      assert_match(/"user_id" = /, sql)
      assert_match(/"deleted_at" IS NULL/, sql)
      assert_no_match(/\*|\b(?:audit|phone|name|note)\b/, sql)
    end
    assert_match(/nickname/, workers.first)
    assert_no_match(/profile/, workers.first)
    assert_match(/profile->'schedule'/, workers.last)
    assert_no_match(/nickname/, workers.last)
    assert_empty queries.grep(/FROM "(?:orders|patients|logs)"/)
    %w[users user_apps].each { |table| assert_equal 2, queries.grep(/FROM "#{table}".*FOR UPDATE/).size }
  end

  test "profile rejects all parameters and schedule requires one real calendar date with no extra fields or body" do
    %w[date=2027-01-06 taker_id=2 user_id=1 appid=another].each do |raw|
      invalid("profile", raw)
    end
    [ "", "date=", "date=2027-02-29", "date=2027-04-31", "date=0000-01-01", "date=2027-1-6",
      "date=2027-01-06T00:00:00Z", "date[]=2027-01-06", "date[day]=2027-01-06", "date=#{@day}&date=#{@day}",
      "date=#{@day}&taker_id=#{@taker.id}", "date=#{@day}&user_id=1", "date=#{@day}&other=" ].each do |raw|
      invalid("schedule", raw)
    end
    %w[profile schedule].each do |action|
      get path(action), params: action == "profile" ? {} : date_query, headers: @auth, env: { "RAW_POST_DATA" => '{"person":1}' }
      error(:bad_request, "invalid_query")
    end
  end

  test "expired, revoked, other app and missing sessions cannot read either route" do
    blocked(:unauthorized, "session_expired", headers: {})
    blocked(:unauthorized, "session_expired", app: @apps.last)
    travel 31.days do
      blocked(:unauthorized, "session_expired")
    end
    MiniProgramSession.new(@apps.first, @auth["Authorization"].delete_prefix("Bearer ")).revoke!
    blocked(:unauthorized, "session_expired")
  end

  test "disabling identity, account or application revokes access and restoring identity does not reuse the token" do
    @identity.update!(status: "disabled")
    blocked(:forbidden, "account_disabled")
    @identity.update!(status: "active")
    blocked(:unauthorized, "session_expired")
    @auth = auth(@identity)
    @worker.update!(status: "disabled")
    blocked(:forbidden, "account_disabled")
    @apps.first.update!(status: "disabled")
    %w[profile schedule].each do |action|
      get path(action), params: action == "profile" ? {} : date_query, headers: @auth
      assert_response :forbidden
      assert_equal "disabled", response.parsed_body["status"]
    end
  end

  test "bad historical schedule data is never presented as rest or a usable shift" do
    [ nil, false, [], "private", { "internal" => 1 }, { "leaves" => {} }, { "weekly" => [] }, { "dates" => nil },
      { "dates" => { "2027-02-29" => [] } }, { "weekly" => { "0" => [] } } ].each do |value|
      set_schedule(value)
      mismatch
    end
    [ nil, {}, false, [ nil ], [ false ], [ @slot.merge("private" => "内部核对记录") ],
      [ @slot.merge("start" => "24:00") ], [ @slot.merge("start" => "8:30") ], [ @slot.merge("end" => "24:01") ],
      [ @slot.merge("start" => "12:00") ], [ @slot.merge("end" => "02:30") ], [ @slot.merge("start" => 0) ],
      [ @slot, @slot.merge("start" => "11:59", "end" => "14:00") ],
      [ { "start" => "12:00", "end" => "15:00" }, @slot ] ].each do |slots|
      set_schedule("dates" => { @day => slots }, "weekly" => { @week => [ @slot ] })
      mismatch
    end
    [ nil, [], 1, [ nil ], [ 0 ], [ -1 ], [ "5" ], [ 3, 3 ], [ 3, 1 ], [ 3.0 ], [ 2**53 ] ].each do |ids|
      set_schedule("weekly" => { @week => [ @slot.merge("service_ids" => ids) ] })
      mismatch
    end
    @taker.update!(status: 0)
    unavailable
  end

  private

  def identity(user, app = @apps.first)
    UserApp.create!(app: app, user: user, openid: SecureRandom.hex)
  end

  def auth(binding)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding).fetch(:token)}" }
  end

  def date_query = { "date" => @day }
  def path(action, app = @apps.first) = "/api/apps/wechat/#{app.appid}/staff/#{action}"
  def all(slot) = slot.merge("service_ids" => nil)
  def set_schedule(data) = @taker.update!(profile: @taker.profile.merge("schedule" => data))

  def assert_day(source, state, slots = [], date = @day)
    expected = { "date" => date, "source" => source, "state" => state, "slots" => slots }
    assert_equal expected, read_action("schedule", { "date" => date })
  end

  def read_action(action, query = {}, headers: @auth, app: @apps.first)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get path(action, app), params: query, headers: headers
    end
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    response.parsed_body
  end

  def unbound(headers = @auth)
    assert_equal({ "status" => nil, "can_enter" => false, "nickname" => nil }, read_action("profile", headers: headers))
    unavailable(headers)
  end

  def unavailable(headers = @auth)
    get path("schedule"), params: date_query, headers: headers
    error(:forbidden, "staff_unavailable")
  end

  def invalid(action, raw)
    get "#{path(action)}?#{raw}", headers: @auth
    error(:bad_request, "invalid_query")
  end

  def mismatch
    get path("schedule"), params: date_query, headers: @auth
    error(:conflict, "staff_mismatch")
  end

  def blocked(status, code, headers: @auth, app: @apps.first)
    %w[profile schedule].each do |action|
      get path(action, app), params: action == "profile" ? {} : date_query, headers: headers
      error(status, code)
    end
  end

  def error(status, code)
    assert_response status
    assert_equal code, response.parsed_body["code"]
    assert_equal %w[code message], response.parsed_body.keys.sort
  end
end
