require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class AppointmentReviewTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.zone.local(2026, 12, 13, 9) }
  include AppointmentService

  Flow = Appointments::Reviews
  Scan = Appointments::ReviewDetection
  Finish = Appointments::Completion
  Rules = Appointments::ReviewRules

  setup do
    @operator = create_authorized_admin!(username: "review_ops", role: "operator")
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 1 })
  end

  test "only a completed original and its two verified participants, once by direction, after extra service" do
    pending(extra: true)
    assert_raises(Patients::Denied) { submit_review }
    travel 1.hour
    complete
    assert_raises(Patients::Denied) { submit_review(session: @c) }
    assert_raises(Patients::Denied) { Flow.mine(@a, @segment.id, direction: 1) }
    assert_raises(Patients::Denied) { submit_review(session: @session, direction: 2) }
    assert_raises(Patients::Denied) { submit_review(session: @desk) }
    [ nil, 0, 6, "4", 1.5 ].each { |v| assert_raises(Catalog::Error) { submit_review(rating: v) } }
    assert_empty Review.scores([ @taker.id ])
    a = submit_review
    assert_equal a, submit_review(session: @b)
    assert_raises(Catalog::Error) { submit_review(key: "second") }
    internal = as_worker { submit_review(session: @session, direction: 2, rating: 1) }
    assert_equal "已通过", internal[:status]
    assert_equal 2, Review.count
    assert_equal "5 星 · 1 条", Review.scores([ @taker.id ])[@taker.id]
    assert_equal [ a[:id] ], entries.map { |e| e[:id] }
    assert_equal "匿名用户", entries.first[:name]
    assert_equal :generic, entries.first[:avatar]
    assert_empty entries.first.keys & %i[order_id order_no user_id patient_id phone]
    @buyer.update!(nickname: "青草地")
    assert_equal "青＊＊", entries.first[:name]
    @buyer.update!(nickname: "山茶13900000000")
    assert_equal "匿名用户", entries.first[:name]
    @taker.update_columns(user_id: @other.id)
    as_worker { assert_raises(Patients::Denied) { Flow.mine(@session, @row.id, direction: 2) } }
    as_worker(@other) { assert_raises(Patients::Denied) { Flow.mine(@c, @row.id, direction: 2) } }
  end

  test "stars, edit deadline, all parts, indexed rejection, correction, stale callback, withdrawal of score and replay" do
    pending
    complete
    a = submit_review(rating: 1)
    travel 23.hours
    b = submit_review(version: 1, key: "edit", content: "准时且细心", photos: [ image, image ])
    assert_equal 1, b[:edits]
    assert_empty entries
    assert_empty Review.scores([ @taker.id ])
    assert_equal :pending, Scan.dispatch(a[:id])
    assert_equal :pending, Scan.receive!(outcome: "pass")
    assert_raises(Catalog::Error) { submit_review(version: 2, key: "changed") }
    detection do
      assert_equal 3, Scan.dispatch(a[:id])
      before = @jobs.dup
      assert_equal 3, Scan.dispatch(a[:id])
      assert_equal before.map { |j| j[:request_id] }, @jobs.last(3).map { |j| j[:request_id] }
      assert_raises(Patients::Denied) { answer(0, app_id: @apps.last.id) }
      assert_raises(Patients::Denied) { answer(0, ticket: "wrong") }
      assert_equal :pending, answer(0, outcome: "unknown")
      assert_equal :recorded, answer(0)
      assert_equal :replayed, answer(0)
      assert_empty entries
      assert_equal :recorded, answer(2, outcome: "reject")
      assert_equal [ "第 2 张图片" ], mine[:issues]
      assert_raises(Patients::Denied) { submit_review(version: 2, key: "fix", keep: [ b[:photos].last ]) }
      travel 2.hours
      fixed = submit_review(version: 2, key: "fix", keep: [ b[:photos].first ], content: "准时且细心")
      assert_equal :late, answer(1)
      assert_equal 2, Scan.dispatch(a[:id])
      answer(-1)
      assert_empty entries
      answer(-2)
      assert_equal [ 5 ], entries.map { |entry| entry[:rating] }
      assert_equal a[:edit_until], mine[:edit_until]
      assert_equal fixed[:id], a[:id]
      assert_raises(Catalog::Error) { submit_review(version: 3, key: "again") }
      assert_equal :replayed, answer(-2)
      assert_equal 1, Review.published.count
      assert_equal "image/jpeg", Flow.public_photo(a[:id], version: 3, attachment_id: fixed[:photos].first).first
      assert_raises(Patients::Denied) { Flow.public_photo(a[:id], version: 2, attachment_id: fixed[:photos].first) }
    end
    assert_not_includes @row.reload.details.to_s, "准时且细心"
    assert_not_includes Log.pluck(:details).to_s, "准时且细心"
  end

  test "prepublication correction persists beyond original deadline, hidden checks stay hidden and privacy reads reauthorize" do
    pending
    travel 3.hours
    complete
    travel 15.days - 1.minute
    a = submit_review(content: "隐私文字")
    detection do
      Scan.dispatch(a[:id])
      travel 1.hour
      answer(0, outcome: "reject")
      assert_equal [ "文字" ], mine[:issues]
      fixed = submit_review(key: "fix", version: 1, photos: [ image ])
      photo = fixed[:photos].first
      assert_equal "image/jpeg", Flow.photo(@b, @row.id, direction: 1, version: 2, attachment_id: photo).first
      assert_raises(Patients::Denied) { Flow.photo(@c, @row.id, direction: 1, version: 2, attachment_id: photo) }
      Scan.dispatch(a[:id])
      assert_raises(Catalog::Error) { moderate("hide", reason: "") }
      assert_raises(Catalog::Error) { moderate("hide", checked: "0") }
      moderate("hide")
      assert_raises(Catalog::Error) { moderate("restore") }
      answer(-1)
      assert_equal "已隐藏", mine[:status]
      assert_nil mine[:edit_until]
      assert_empty entries
      assert_raises(Patients::Denied) { Flow.public_photo(a[:id], version: 2, attachment_id: photo) }
      moderate("restore")
      assert_equal 0, mine[:edits]
      assert_equal Time.current + 24.hours, Time.iso8601(mine[:edit_until])
      assert_equal 1, entries.size
      moderate("hide")
      assert_empty entries
      assert_equal :replayed, answer(-1)
      assert_empty entries
      assert_raises(Patients::Denied) { Flow.public_photo(a[:id], version: 2, attachment_id: photo) }
    end
  end

  test "settings coexist with complaints and only future deadlines change" do
    record = Setting.create!(key: "reviews", settings: { "respond_hours" => 8, "unrelated" => 1 })
    values = { "submit_days" => "1", "edit_hours" => "2", "low_stars" => "2" }
    token = Rules.version(record)
    assert_raises(Patients::Denied) { Rules.save!(@desk, token, values) }
    assert_raises(Catalog::Error) { Rules.save!(@operator, token, values.merge("low_stars" => "6")) }
    Rules.save!(@operator, token, values)
    assert_equal [ 8, 1, 2 ], record.reload.settings.values_at("respond_hours", "unrelated", "edit_hours")
    pending
    complete
    assert_raises(Catalog::Error) { Rules.save!(@operator, token, values) }
    Rules.save!(@operator, Rules.version(record), values.merge("submit_days" => "3"))
    travel 25.hours
    assert_raises(Catalog::Error) { submit_review }
    assert_empty entries
  end

  test "audit failure rolls back text photos and status, no duplicate stars after a star edit" do
    pending
    complete
    fail_audit("added") { submit_review(content: "资料", photos: [ image ]) }
    assert_nil @row.reload.details["review_controls"]
    assert_empty Review.all
    assert_empty ActiveStorage::Attachment.where(record_type: "Review")
    submit_review
    submit_review(version: 1, key: "edit", rating: 2)
    assert_equal "2 星 · 1 条", Review.scores([ @taker.id ])[@taker.id]
    assert_raises(Catalog::Error) { submit_review(key: "again", version: 2) }
  end

  test "scoped staff read both directions only in the back office, links recheck grants and versions" do
    pending
    complete
    a = submit_review(content: "感谢认真服务", photos: [ image ])
    detection do
      Scan.dispatch(a[:id])
      answer(0)
      answer(1)
      internal = as_worker { submit_review(direction: 2, session: @session, rating: 2, content: "内部沟通依据") }
      assert_not_includes internal.to_s, "内部沟通依据"
      assert_equal "待检测", internal[:status]
      Scan.dispatch(internal[:id])
      answer(-1)
    end
    assert_not_includes entries.to_s, "内部沟通依据"
    assert_not_includes mine.to_s, "内部沟通依据"
    url = admins_order_path(@row, review: "public", q: @row.order_no)
    sign_in @desk
    get admins_orders_path(review: "public")
    assert_response :ok
    assert_includes response.body, @row.order_no
    assert_not_includes response.body, "内部沟通依据"
    get url
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_includes response.body, "内部沟通依据"
    assert_select "#review-#{a[:id]}", text: /感谢认真服务/
    args = { review_id: a[:id], version: 1, attachment_id: a[:photos].first, mode: "view" }
    post review_photo_admins_order_path(@row), params: args
    assert_response :ok
    assert_equal "image/jpeg", response.media_type
    assert_includes response.headers["Cache-Control"], "no-store"
    post review_photo_admins_order_path(@row), params: args.merge(version: 2)
    assert_response :not_found
    params = { review_visibility: { id: a[:id], version: 1, order_version: version, step: "hide", reason: "核实隐私图片", checked: "1" } }
    path = review_visibility_admins_order_path(@row, review: "public", q: @row.order_no)
    post path, params: params
    assert_redirected_to "#{url}#review-#{a[:id]}"
    assert_empty entries
    assert_no_difference("Log.count") { post path, params: params }
    log = Log.find_by!(action: "appointment.review_hidden")
    get admins_operation_log_path(log)
    assert_response :ok
    assert_includes response.body, "隐藏隐私评价"
    assert_not_includes response.body, "核实隐私图片"
    assert_not_includes response.body, "内部沟通依据"
    get admins_order_path(@row, review_log: log.id)
    assert_response :ok
    get admins_review_settings_path
    assert_response :forbidden
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @other.id ]))
    post review_photo_admins_order_path(@row), params: args
    assert_response :not_found
    post path, params: params
    assert_response :not_found
    get admins_operation_log_path(log)
    assert_response :not_found
    sign_in @operator
    get admins_review_settings_path
    assert_response :ok
    get admins_taker_path(@taker)
    assert_response :ok
    assert_includes response.body, "暂无评价"
  end

  test "true partial completion retains eligibility while an unresolved handover is not evidence" do
    serving(cash: true)
    travel 1.hour
    args = { checks: %w[parties service], note: "已核实实际履行" }
    Finish.handle!(@desk, @row.id, version: version, decision: "interrupt", **args)
    Finish.handle!(@desk, @row.id, version: version, decision: "partial", commission: "120", refund: "0", **args)
    assert_equal "partial", @row.reload.fulfillment["completion_method"]
    assert_equal 0, mine[:version]
    @row.assignment["handover"] = { "status" => "manual" }
    @row.update_columns(details: @row.details)
    assert_raises(Patients::Denied) { submit_review }
    @row.assignment["handover"] = { "status" => "requested" }
    @row.update_columns(details: @row.details)
    submit_review
    assert_equal @taker.id, Review.sole.taker_id
  end

  test "late first review denied and privacy changes and callback audit failures undo the score change" do
    pending
    complete
    a = submit_review(content: "认真")
    detection do
      Scan.dispatch(a[:id])
      fail_audit("checked") { answer(0) }
      assert_empty entries
      assert_equal "待检测", mine[:status]
      answer(0)
    end
    fail_audit("hidden") { moderate("hide") }
    assert_equal 1, entries.size
    travel 24.hours
    assert_raises(Catalog::Error) { submit_review(version: 1, key: "late") }
  end

  test "verified last segment controls both directions independently from the commission payee" do
    pending
    complete
    successor = Taker.create!(area: @area, user: @other, name: "陆雪", nickname: "小陆", phone: "13900000223", status: 1)
    data = @row.reload.fulfillment
    split = (Time.iso8601(data["started_at"]) + 1.hour).iso8601(6)
    segments = [
      { "taker_id" => @taker.id, "user_id" => @worker.id, "started_at" => data["started_at"], "ended_at" => split },
      { "taker_id" => successor.id, "user_id" => @other.id, "started_at" => split, "ended_at" => data["ended_at"] }
    ]
    # Simulate the verified segment receipt from the handover process. The
    # existing manual coordination note is deliberately insufficient.
    receipt = Log.record!(actor: @desk, target: @row, category: "appointment", action: "appointment.handover",
      details: { segments_digest: Appointments::Checkout.fingerprint(segments.map(&:values).to_json) })
    @row.assignment["handover"] = { "status" => "verified", "attempt_no" => data["attempt_no"], "segments" => segments,
      "reviewer_id" => @desk.id, "event_id" => receipt.id, "evidence" => "已核实际起止" }
    @row.update_columns(details: @row.details)
    submit_review
    assert_empty entries
    assert_equal [ 5 ], Flow.public_entries(successor.id).pluck(:rating)
    assert_equal @worker.id, @row.reload.details["commission_payee_id"]
    as_worker { assert_raises(Patients::Denied) { submit_review(session: @session, direction: 2) } }
    as_worker(@other) { submit_review(session: @c, direction: 2) }
    assert_equal [ successor.id ], Review.distinct.pluck(:taker_id)
    @row.reload.details.delete("review_controls")
    assert_not @row.save
  end

  private

  def detection
    @jobs = []
    client = Object.new
    jobs = @jobs
    client.define_singleton_method(:submit) { |**data| jobs << data }
    client.define_singleton_method(:verify) { |data| data }
    adapter = Scan.singleton_class
    original = adapter.instance_method(:adapter)
    adapter.define_method(:adapter) { client }
    yield
  ensure
    adapter.define_method(:adapter, original)
    adapter.send(:private, :adapter)
  end

  def answer(index, **args)
    job = @jobs.fetch(index)
    Scan.receive!(job.slice(:app_id, :ticket).merge(outcome: "pass", reference: "reference-#{index}").merge(args))
  end

  def submit_review(session: @a, **args)
    Flow.submit!(session, @row.id, **{ version: 0, direction: 1, rating: 5, key: "first" }.merge(args))
  end

  def moderate(step, **args)
    Flow.moderate!(@desk, @row.id, **{ review_id: mine[:id], order_version: version, version: mine[:version],
      step: step, checked: "1", reason: "已核对病历隐私" }.merge(args))
  end

  def mine = Flow.mine(@b, @row.id, direction: 1)
  def entries = Flow.public_entries(@taker.id)
  def complete = Finish.confirm!(@a, @row.id, version: version)
  def image = fixture_file_upload("cover.jpg", "image/jpeg")

  def pending(extra: false)
    serving(cash: true)
    if extra
      @segment = settle(reserve, setup: false)
      travel_to @segment.scheduled_at
      enter(@segment)
      travel 1.hour
      finish(@segment)
    else
      travel_to @at + 5.hours
    end
    as_worker { Finish.submit!(@session, @row.id, **current(@row.reload)) }
  end

  def fail_audit(action)
    callback = ->(log) { raise "audit" if log.action == "appointment.review_#{action}" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { yield }
  ensure
    Log.skip_callback(:create, :before, callback)
  end
end
