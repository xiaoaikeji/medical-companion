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
    as_worker { assert_raises(Patients::Denied) { Appeal.received(@session, @row.id) } }
    as_worker(@other) do
      submit_review(session: @c, direction: 2)
      Appeal.request!(@c, @row.id, review_id: review.id, version: 1, reason: "已核实交接")
    end
    assert_equal @other.id, review.appeal["applicant_id"]
    assert_equal [ successor.id ], Review.distinct.pluck(:taker_id)
    @row.reload.details.delete("review_controls")
    assert_not @row.save
  end

  Cases = Appointments::ReviewCases
  Appeal = Appointments::ReviewAppeal

  test "one low follow-up per direction, edit pending, later approved high, separate internal rating, history and refunds" do
    pending
    complete
    state = finances
    low = submit_review(rating: 1)
    as_worker { submit_review(session: @session, direction: 2, rating: 2) }
    assert_equal 2, Cases.pending(@desk).size
    assert_equal 2, Log.where(action: "appointment.review_low").count
    assert_equal [ 1 ], entries.pluck(:rating)
    assert_raises(Catalog::Error) { handle_review_case("contact", contact: "") }
    fail_audit("contact") { handle_review_case("contact") }
    assert_empty review.follow_up["events"]
    handle_review_case("contact")
    at = review.follow_up["submitted_at"]
    travel 23.hours
    submit_review(key: "edit", version: 1, photos: [ image ])
    assert_empty entries
    assert_equal false, review.follow_up["active"]
    travel 2.hours
    detection do
      Scan.dispatch(low[:id])
      assert_equal :recorded, answer(0)
      assert_equal :replayed, answer(0)
    end
    assert_equal [ 5 ], entries.pluck(:rating)
    assert_equal [ "processing", false, at, 2, 5 ], review.follow_up.values_at("status", "active", "submitted_at", "version", "rating")
    assert_equal [ 1 ], review.follow_up["notified"]
    assert_equal 1, review.follow_up["events"].size
    assert_raises(Catalog::Error) { handle_review_case("finish", result: "") }
    handle_review_case("finish")
    assert_equal 1, Cases.pending(@desk).size
    assert_equal "closed", review.follow_up["status"]
    assert_raises(Catalog::Error) { handle_review_case("finish") }
    assert_equal state, finances
    assert_not_includes @row.reload.details.to_s, "已与本人联系"
  end

  test "a low version is notified once after release, including restore and a new threshold" do
    pending
    complete
    record = Setting.create!(key: "reviews", settings: { "low_stars" => 2 })
    submit_review(rating: 3)
    assert_nil review.follow_up
    b = submit_review(version: 1, key: "edit", content: "核实评分", rating: 2)
    detection do
      Scan.dispatch(b[:id])
      answer(0)
    end
    assert_equal [ 2 ], review.follow_up["notified"]
    record.update!(settings: { "low_stars" => 1 })
    moderate("hide")
    assert_not review.follow_up["active"]
    moderate("restore")
    assert review.follow_up["active"]
    assert_equal 1, Log.where(action: "appointment.review_low").count
  end

  test "received review verifies actual worker, photos stay private and a stale appeal never restores or hides the new version" do
    pending
    complete
    old = submit_review(content: "旧版内容", rating: 2, photos: [ image ])
    detection do
      Scan.dispatch(old[:id])
      answer(0)
      answer(1)
    end
    before = finances
    assert_raises(Patients::Denied) { Appeal.received(@session, @row.id) }
    as_worker do
      assert_raises(Patients::Denied) { Appeal.received(@a, @row.id) }
      assert_raises(Catalog::Error) { appeal(reason: "") }
      assert_raises(Catalog::Error) { appeal(version: 9) }
      fail_audit("appealed") { appeal(photos: [ image ]) }
      assert_nil review.appeal
      assert_empty review.appeal_photos
    end
    claim = as_worker { appeal(photos: [ image ]) }
    assert_match BusinessNumber::FORMAT, claim["no"]
    assert_equal claim, as_worker { appeal }
    assert_equal [ 2 ], entries.pluck(:rating)
    proof = { no: claim["no"], attachment_id: claim["attachment_ids"].first }
    assert_equal "image/jpeg", as_worker { Appeal.photo(@session, @row.id, **proof) }.first
    assert_raises(Patients::Denied) { Appeal.photo(@session, @row.id, **proof) }
    assert_raises(Patients::Denied) { Flow.public_photo(old[:id], version: 1, attachment_id: proof[:attachment_id]) }
    assert_raises(Patients::Denied) { Appeal.staff_photo(@desk, @row.id, review_id: old[:id], kind: "proof", **proof.merge(no: "other")) }
    assert_raises(Catalog::Error) { handle_review_case("keep") }
    handle_review_case("accept")
    stale = version
    submit_review(version: 1, key: "second", rating: 5, content: "新版内容")
    detection do
      Scan.dispatch(old[:id])
      answer(0)
    end
    assert_equal [ 5 ], entries.pluck(:rating)
    assert_raises(Catalog::Error) { handle_review_case("hide", order_version: stale, version: 1) }
    assert_equal "image/jpeg", Appeal.staff_photo(@desk, @row.id, review_id: old[:id], no: claim["no"],
      attachment_id: old[:photos].first, kind: "original").first
    moderate("hide")
    fail_audit("keep") { handle_review_case("keep") }
    assert_equal "processing", review.appeal["status"]
    handle_review_case("keep")
    assert_empty entries
    assert_equal 1, review.appeal["version"]
    assert_equal 2, review.appeal["decided_version"]
    assert_raises(Catalog::Error) { handle_review_case("keep") }
    progress = as_worker { Appeal.received(@session, @row.id) }
    assert_equal "已核实并保留处理结果", progress.dig(:appeal, "reply")
    assert_equal progress[:appeal], as_worker { appeal }
    assert_equal 1, review.control["appeals"].size
    [ "内部履行依据", "原版申诉理由", "旧版内容", "新版内容" ].each do |value|
      assert_not_includes progress.to_s, value
      assert_not_includes Log.pluck(:details).to_s, value
      assert_not_includes @row.reload.details.to_s, value
    end
    assert_equal before, finances
    @taker.update_columns(user_id: @other.id)
    as_worker { assert_raises(Patients::Denied) { Appeal.received(@session, @row.id) } }
    as_worker(@other) { assert_raises(Patients::Denied) { Appeal.received(@c, @row.id) } }
  end

  test "hiding requires verified privacy on the actual version and final audit failure restores score, follow-up and outcome" do
    pending
    complete
    a = submit_review(rating: 2, content: "示例内容")
    detection do
      Scan.dispatch(a[:id])
      answer(0)
    end
    as_worker { appeal }
    handle_review_case("accept")
    assert_raises(Catalog::Error) { handle_review_case("hide", privacy: "0") }
    assert_raises(Catalog::Error) { handle_review_case("hide", basis: "") }
    assert_raises(Patients::Denied) { handle_review_case("hide", original_version: 2) }
    fail_audit("hide") { handle_review_case("hide") }
    assert_equal 1, entries.size
    assert review.follow_up["active"]
    assert_equal "processing", review.appeal["status"]
    assert_equal %i[appeal follow_up], Cases.pending(@desk).pluck(:kind).sort
    handle_review_case("hide")
    assert_equal [ :follow_up ], Cases.pending(@desk).pluck(:kind)
    assert_empty entries
    assert_not review.follow_up["active"]
    assert_equal "closed", review.appeal["status"]
    assert_equal 1, Log.where(action: "appointment.review_hidden").count
    assert_equal "hide", review.appeal["decision"]
  end

  test "case filters stay scoped and actions, evidence, logs and old links recheck permissions" do
    pending
    complete
    a = submit_review(rating: 2, content: "原评价摘要")
    detection do
      Scan.dispatch(a[:id])
      answer(0)
    end
    claim = as_worker { appeal(photos: [ image ]) }
    sign_in @desk
    context = { owner: @buyer.id, patient: @patient.id, app_id: @apps.first.id, q: @row.order_no, review: "appeal" }
    %w[low appeal].each do |key|
      get admins_orders_path(context.merge(review: key))
      assert_response :ok
      assert_select "tbody tr", 1
      assert_not_includes response.body, "原版申诉理由"
    end
    get admins_order_path(@row, context)
    assert_response :ok
    assert_includes response.body, "受理申诉"
    assert_includes response.body, "原版申诉理由"
    url = review_case_admins_order_path(@row, context)
    proof_url = review_evidence_admins_order_path(@row)
    proof = { no: claim["no"], kind: "proof", attachment_id: claim["attachment_ids"].first, mode: "download", review_id: a[:id] }
    post proof_url, params: proof
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "image/jpeg", response.media_type
    post proof_url, params: proof.merge(kind: "original")
    assert_response :not_found
    input = { id: a[:id], version: 1, order_version: version, step: "accept", no: claim["no"], original_version: 1, checked: "1" }
    post url, params: { review_case: input }
    assert_redirected_to admins_order_path(@row, context.merge(anchor: "review-#{a[:id]}"))
    follow_redirect!
    assert_includes response.body, "保留现状"
    assert_no_difference("Log.count") { post url, params: { review_case: input } }
    event = Log.find_by!(action: "appointment.review_accept")
    get admins_operation_log_path(event)
    assert_response :ok
    assert_includes response.body, claim["no"]
    assert_not_includes response.body, "原版申诉理由"
    input.merge!(order_version: version, step: "keep", basis: "内部依据")
    post url, params: { review_case: input }
    assert_response :unprocessable_content
    assert_select "#review-#{a[:id]}-keep[data-reopen]"
    assert_select "#review-#{a[:id]}-keep textarea", text: "内部依据"
    consent = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    consent.update!(settings: consent.settings.merge("app_ids" => [ @apps.last.id ]))
    post proof_url, params: proof
    assert_response :not_found
    post url, params: { review_case: input.merge(reply: "已核实") }
    assert_response :not_found
    get admins_operation_log_path(event)
    assert_response :not_found
    assert_empty Cases.pending(@desk)
    assert_equal "processing", review.appeal["status"]
  end

  test "admin sees a single unchanged review and only published score history after a genuine edit" do
    pending
    complete
    sign_in @desk
    get admins_order_path(@row)
    assert_select "main > .flex-fill [data-order-sections].d-grid.flex-fill > #order-reviews > .card.h-100 .empty.flex-fill", text: /暂无评价/
    a = submit_review(rating: 2, content: "此前未通过的草稿")
    detection do
      Scan.dispatch(a[:id])
      answer(0, outcome: "reject")
    end
    submit_review(rating: 2, content: "已公开的文字", version: 1, key: "retry")
    pass_review(a)
    get admins_order_path(@row)
    assert_response :ok
    assert_select "#review-#{a[:id]}", text: /已公开的文字/
    refute_includes response.body, "历史评价"
    refute_includes response.body, "此前未通过的草稿"
    assert_plain_copy
    travel 1.hour
    submit_review(rating: 4, content: "后来的评价", version: 2, key: "edit")
    get admins_order_path(@row)
    assert_select "#review-history-#{a[:id]} strong", count: 1, text: "2 星"
    assert_select "[aria-label=申诉前后对照]", count: 0
    refute_includes response.body, "已公开的文字"
    refute_includes response.body, "此前未通过的草稿"
    assert_plain_copy
  end

  test "same rating and new text keep one copy of shared photos, appeal proof stays separate" do
    pending
    complete
    a = submit_review(rating: 2, content: "需要核实路程", photos: [ image ])
    pass_review(a)
    claim = as_worker { appeal(photos: [ image ]) }
    handle_review_case("accept")
    previous = version
    sign_in @desk
    get admins_order_path(@row)
    assert_select "[aria-label=申诉前后对照]", count: 0
    assert_select "#review-history-#{a[:id]}", count: 0
    assert_select "#order-reviews .empty", count: 0
    assert_select "#review-#{a[:id]}.gap-3 > section.card", count: 3
    assert_select "#review-#{a[:id]} > #low-#{a[:id]}.card > .card-header", text: /差评跟进/
    assert_select "#review-#{a[:id]} > #appeal-#{claim['no']}.card > .card-header", text: /评价申诉/
    %w[申诉编号 提交时间 申诉原因].each { |label| assert_select "#appeal-#{claim['no']} .card-body dt", text: label }
    assert_select "#review-#{a[:id]} .card-header .btn-sm", count: 0
    assert_equal 1, response.body.scan("需要核实路程").size
    assert_plain_copy
    travel 5.minutes
    submit_review(rating: 2, content: "改为核实排队情况", keep: a[:photos], version: 1, key: "edit")
    pass_review(a)
    get admins_order_path(@row)
    assert_select "[aria-label=申诉前后对照] .col-md-6", count: 2
    assert_select "[aria-label=申诉前后对照]", text: /申诉时的评价.*需要核实路程.*当前评价.*改为核实排队情况/m
    assert_select "#review-#{a[:id]} form[action=?]", review_photo_admins_order_path(@row), count: 2
    assert_select "input[value=original]", count: 0
    assert_select "input[value=proof]", count: 2
    assert_select "#review-#{a[:id]}-keep", text: /申诉后修改.*文字/m
    assert_plain_copy
    old = { id: a[:id], version: 1, order_version: previous, no: claim["no"], original_version: 1, step: "hide",
      basis: "核实旧截图", reply: "已核实", checked: "1", privacy: "1" }
    assert_no_difference("Log.count") { post review_case_admins_order_path(@row), params: { review_case: old } }
    follow_redirect!
    assert_includes response.body, "请核对最新评价和办理记录"
    assert_equal "processing", review.appeal["status"]
    handle_review_case("hide")
    get admins_order_path(@row)
    assert_select "#review-#{a[:id]}", text: /已隐藏评价并结案/
    assert_equal 1, response.body.scan("内部履行依据").size
    assert_plain_copy
    log = Log.find_by!(action: "appointment.review_hide")
    assert_equal [ 2, 1 ], log.details.values_at("version", "original_version")
    get admins_operation_log_path(log)
    assert_includes response.body, "隐藏评价并结案"
    refute_includes response.body, "内部履行依据"
    assert_select "dt", text: /版本/, count: 0
    assert_plain_copy
  end

  test "same stars and text with a different photo compare the protected evidence, never a public link" do
    pending
    complete
    a = submit_review(rating: 2, content: "两次相同的说明", photos: [ image ])
    pass_review(a)
    claim = as_worker { appeal }
    submit_review(rating: 2, content: "两次相同的说明", photos: [ fixture_file_upload("storage.png", "image/png") ],
      version: 1, key: "replace")
    pass_review(a)
    sign_in @desk
    get admins_order_path(@row)
    assert_response :ok
    assert_equal 1, response.body.scan("两次相同的说明").size
    assert_select "[aria-label=申诉前后对照] input[value=original]", count: 2
    assert_select "[aria-label=申诉前后对照] form[action=?]", review_photo_admins_order_path(@row), count: 2
    assert_select "[aria-label=申诉前后对照] img", count: 0
    assert_plain_copy
    old = { review_id: a[:id], no: claim["no"], attachment_id: a[:photos].first, kind: "original", mode: "view" }
    post review_evidence_admins_order_path(@row), params: old
    assert_response :ok
    assert_equal "image/jpeg", response.media_type
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").destroy!
    get admins_order_path(@row)
    assert_response :forbidden
    post review_evidence_admins_order_path(@row), params: old
    assert_response :forbidden
  end

  test "identical resubmission has no comparison, and missing history never offers a guessed before state" do
    pending
    complete
    a = submit_review(rating: 2, content: "重复提交的说明")
    pass_review(a)
    as_worker { appeal }
    submit_review(rating: 2, content: "重复提交的说明", version: 1, key: "same")
    pass_review(a)
    sign_in @desk
    get admins_order_path(@row)
    assert_equal 1, response.body.scan("重复提交的说明").size
    assert_select "[aria-label=申诉前后对照]", count: 0
    refute_includes response.body, "历史评价"
    info = review
    info.control["history"].shift
    summary = Admins::ReviewSummary.new(info)
    assert summary.missing?
    assert_empty summary.history
    assert_empty summary.changes
  end

  test "taker detail charts the public stars and links only current public reviews on authorized originals" do
    sign_in @operator
    get admins_taker_path(@taker)
    assert_select "#public-rating", text: /暂无评价/
    assert_select "#public-rating [role=progressbar], #public-rating [role=img], a[data-public-review], #public-review-list", count: 0
    assert_no_match(/0 星/, css_select("#public-rating").text)

    pending
    complete
    submit_review
    original = review
    four = copy_review(4)
    two = copy_review(2)
    hidden = copy_review(1, status: 3)
    unapproved = copy_review(1, status: 0)
    reverse = copy_review(1, direction: 2)

    get admins_taker_path(@taker)
    assert_select "a[data-taker-metric][href='#public-rating']", text: /3\.67 星 · 3 条/
    assert_select "#public-rating [role=img][aria-label='平均 3.67 星，满分 5 星']"
    assert_equal [ 1, 1, 0, 1, 0 ], css_select("#public-rating [role=progressbar]").map { |node| node["aria-valuenow"].to_i }
    assert_select "[data-rating='5'] [role=progressbar][aria-valuetext='1 条，占 33.33%']"
    assert_select "[data-rating-filter]", count: 3
    assert_select "button[aria-controls='public-review-list'][aria-expanded='false']", text: /查看评价/
    assert_select "#public-review-list.collapse:not(.show)"
    assert_equal review_paths(original, four, two).sort, review_links.sort
    [ hidden, unapproved, reverse ].each { |row| assert_not_includes response.body, row.order.order_no }

    get admins_order_path(@row, anchor: "review-#{original.id}")
    assert_select "#order-reviews #review-#{original.id}"

    get admins_taker_path(@taker, review_stars: 4)
    assert_select "#public-review-list.collapse.show"
    assert_equal review_paths(four), review_links

    official = App.create!(provider: "wechat", app_type: "official_account", status: "active", nickname: "公众号", appid: "wx#{SecureRandom.hex(8)}")
    Order.where(id: two.order_id).update_all(app_id: official.id)
    get admins_taker_path(@taker)
    assert_select "#public-rating", text: /3\.67 星 · 3 条/
    assert_equal review_paths(original, four).sort, review_links.sort
    assert_not_includes response.body, two.order.order_no
    get admins_taker_path(@taker, review_stars: 2)
    assert_select "#public-review-list", text: /可查看的 2 星原单评价 0 条/
    assert_select "#public-review-list a", text: "查看全部星级"
    assert_empty review_links

    App.wechat_mini_programs.update_all(app_type: "official_account")
    get admins_taker_path(@taker)
    assert_response :success
    assert_select "#public-rating", text: /当前权限下没有可查看的原单评价/
    assert_select "#public-rating [role=progressbar]", count: 5
    assert_select "[data-rating-filter], a[data-public-review], #public-review-list", count: 0
  end

  test "many public reviews are paged without per-row queries" do
    sign_in @operator
    pending
    complete
    submit_review
    get admins_taker_path(@taker)
    few = query_count { get admins_taker_path(@taker) }
    assert_operator few, :>, 0
    22.times { copy_review(5) }
    assert_equal few, query_count { get admins_taker_path(@taker) }
    assert_equal 20, review_links.size
    assert_equal [ 23, 0, 0, 0, 0 ], css_select("#public-rating [role=progressbar]").map { |node| node["aria-valuenow"].to_i }
    first = review_links
    get admins_taker_path(@taker, review_page: 2)
    assert_select "#public-review-list.collapse.show"
    assert_equal 3, review_links.size
    assert_empty first & review_links
    get admins_taker_path(@taker, review_page: 99, review_stars: "bad")
    assert_equal 3, review_links.size
  end

  private

  # Distribution fixtures: copy the genuinely completed and reviewed original.
  def copy_review(rating, status: 1, direction: 1)
    origin = @row.reload
    number = (@copies = @copies.to_i + 1)
    attributes = origin.attributes.except("id").merge("order_no" => "#{origin.order_no}-#{number}",
      "idempotency_key" => "copy-#{number}", "payment_no" => format("%020d", number),
      "payment" => origin.payment.merge("transaction_no" => "990000#{number}"))
    order_id = Order.insert_all!([ attributes ], returning: :id).rows.sole.sole
    id = Review.insert_all!([ review.attributes.except("id").merge("order_id" => order_id, "rating" => rating,
      "status" => status, "direction" => direction) ], returning: :id).rows.sole.sole
    Review.find(id)
  end

  def review_links = css_select("a[data-public-review]").map { |node| node["href"] }

  def review_paths(*rows) = rows.map { |row| admins_order_path(row.order_id, anchor: "review-#{row.id}") }

  def query_count
    count = 0
    # Cache hits count too: they still reveal a query issued for each row.
    counter = ->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  def pass_review(a)
    detection do
      Scan.dispatch(a[:id])
      @jobs.each_index { |i| answer(i) }
    end
  end

  def assert_plain_copy
    refute_match(/第\s*\d+\s*版|本版|当前版|被申诉版本|版本不符|原版图片/, response.body)
  end

  def review = Review.find_by!(order_id: @row.id, direction: 1)

  def finances
    @row.reload
    [ @row.status, @row.refund_status, @row.refunded, @row.details["commission"].deep_dup, Fund.count, @taker.reload.status ]
  end

  def appeal(**args)
    Appeal.request!(@session, @row.id, **{ review_id: review.id, version: 1, reason: "原版申诉理由" }.merge(args))
  end

  def handle_review_case(step, **args)
    row = review
    Cases.handle!(@desk, @row.id, **{ review_id: row.id, version: row.version, order_version: version,
      checked: "1", step: step, no: row.appeal&.fetch("no"), original_version: 1, contact: "已与本人联系",
      result: "已核实完毕", basis: "内部履行依据", reply: "已核实并保留处理结果", privacy: "1" }.merge(args))
  end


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
