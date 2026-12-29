require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramAppointmentComplaintsTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.zone.local(2026, 12, 13, 9) }
  include AppointmentService

  Cases = Appointments::Complaint
  CREATE = "complaints"
  WITHDRAW = "complaints/withdraw"

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 1 })
    @headers = auth
  end

  test "a text complaint is limited to the original, redacted in logs, visible to its buyer and replayed across bindings" do
    @row = booked
    body = details.merge(description: "  请核实陪诊员到院的时间  ")
    result = submit_action(CREATE, body)
    assert_equal %w[[FILTERED] [FILTERED]], request.filtered_parameters.values_at("key", "description")
    assert_equal [ "pending", 1 ], result.values_at("status", "complaint_version")
    item = @row.reload.details.fetch("complaints").fetch(result["no"])
    assert_equal [ @row.id ], item["row_ids"]
    assert_empty item["attachment_ids"]
    logs = Log.where(action: "appointment.complaint_submitted").sole
    [ body[:key], body[:description].strip ].each do |secret|
      assert_not_includes logs.details.to_json, secret
      assert_not_includes @row.details.to_json, secret
      assert_not_includes response.body, secret
    end

    assert_no_difference("Log.count") do
      assert_equal result, submit_action(CREATE, body.merge(description: body[:description].strip), app: @apps.last)
      get path(CREATE), headers: @headers
      assert_response :ok
      item = response.parsed_body.fetch("items").sole
      assert_equal [ result["no"], result["version"], body[:description].strip ],
        item.values_at("no", "order_version", "description")
    end
  end

  test "the same key cannot change the text, type or original scope and a different key needs the current version" do
    @row = booked
    body = details
    first = submit_action(CREATE, body)
    reject(CREATE, body.merge(description: "核对服务结束时间"))
    reject(CREATE, body.merge(type: "收费问题", version: version))
    reject(CREATE, body.merge(key: "service-end"))
    second = submit_action(CREATE, details("service-end").merge(type: "收费问题"))
    refute_equal first["no"], second["no"]
    replay = submit_action(CREATE, body)
    assert_equal first.merge("version" => second["version"]), replay
    assert_equal 2, Cases.history(@a, @row.id).size
  end

  test "a withdrawal retains replies, uses both versions and a retry returns only the original withdrawn complaint" do
    @row = booked
    body = details
    first = submit_action(CREATE, body)
    handle_complaint(first["no"], "reply")
    current = submit_action(CREATE, body)
    assert_equal [ "processing", 2 ], current.values_at("status", "complaint_version")
    reject(WITHDRAW, cancellation(current).merge(version: first["version"]))
    reject(WITHDRAW, cancellation(current).merge(complaint_version: first["complaint_version"]))
    withdrawn = submit_action(WITHDRAW, cancellation(current), app: @apps.last)
    assert_equal [ "withdrawn", 3 ], withdrawn.values_at("status", "complaint_version")
    assert_raises(Catalog::Error) { handle_complaint(first["no"], "close") }
    assert_no_difference("Log.count") do
      assert_equal withdrawn, submit_action(WITHDRAW, cancellation(current))
      assert_equal withdrawn, submit_action(CREATE, body)
    end
    events = Appointments::ComplaintCase.find!(@row.reload, first["no"]).history
    assert_equal %w[submitted reply withdrawn], events.pluck("step")
    assert_equal "核对院区排班", events[1]["internal_note"]
  end

  test "closing wins before withdrawal and submitting the same key still reports the original closed receipt" do
    @row = booked
    body = details
    first = submit_action(CREATE, body)
    handle_complaint(first["no"], "close")
    current = submit_action(CREATE, body)
    assert_equal [ "closed", 2 ], current.values_at("status", "complaint_version")
    reject(WITHDRAW, cancellation(first))
    reject(WITHDRAW, cancellation(current))
    assert_equal 0, Log.where(action: "appointment.complaint_withdrawn").count
  end

  test "only the last withdrawal resumes the original remaining duration and a replay never extends the deadline" do
    serving(cash: true)
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    due = Time.iso8601(@row.reload.fulfillment.fetch("completion_due_at"))
    travel_to due - 4.hours
    first = submit_action(CREATE, details)
    assert_equal 14400, @row.reload.fulfillment["completion_remaining_seconds"]
    travel 1.hour
    second = submit_action(CREATE, details("charge").merge(type: "其他"))
    submit_action(WITHDRAW, cancellation(first).merge(version: version))
    assert_nil @row.reload.fulfillment["completion_due_at"]
    assert_equal 14400, @row.fulfillment["completion_remaining_seconds"]
    travel 2.hours
    input = cancellation(second).merge(version: version)
    receipt = submit_action(WITHDRAW, input)
    resumed = Time.iso8601(@row.reload.fulfillment.fetch("completion_due_at"))
    assert_equal Time.current + 4.hours, resumed
    travel 30.minutes
    assert_equal receipt, submit_action(WITHDRAW, input)
    assert_equal resumed, Time.iso8601(@row.reload.fulfillment.fetch("completion_due_at"))
  end

  test "an existing image is never accepted as a text replay but its owner can withdraw without exposing the attachment" do
    @row = booked
    body = details
    item = Cases.request!(@a, @row.id, **body, photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ])
    reject(CREATE, body)
    receipt = submit_action(WITHDRAW, versioned(item))
    assert_equal "withdrawn", receipt["status"]
    assert_equal item["attachment_ids"], @row.reload.complaint_photos_attachments.ids
  end

  test "an existing segment complaint is withdrawn only through its parent and cannot be replayed as an original claim" do
    serving(cash: true)
    extra = settle(reserve, setup: false)
    body = details
    item = Cases.request!(@a, @row.id, **body, row_ids: [ extra.id ])
    reject(CREATE, body)
    post path(WITHDRAW, number: extra.order_no), params: versioned(item), headers: @headers, as: :json
    assert_response :not_found
    assert_empty response.body
    receipt = submit_action(WITHDRAW, versioned(item))
    assert_equal "withdrawn", receipt["status"]
    assert_equal "withdrawn", extra.reload.details.dig("complaints", item["no"], "status")
    assert_equal "paid", extra.payment_status
    assert_empty extra.refund_items
  end

  test "neither a different order number nor another buyer or worker can supply the case number" do
    @row = booked
    first = submit_action(CREATE, details)
    other = booked(key: "tomorrow", at: @at.tomorrow)
    post path(WITHDRAW, number: other.order_no), params: cancellation(first).merge(version: other.lock_version), headers: @headers, as: :json
    assert_response :not_found
    assert_empty response.body
    [ [ CREATE, details("new") ], [ WITHDRAW, cancellation(first) ] ].each do |action, body|
      post path(action), params: body, as: :json
      assert_response :unauthorized
      post path(action, app: @apps.last), params: body, headers: @headers, as: :json
      assert_response :unauthorized
      post path(action, number: "01"), params: body, headers: @headers, as: :json
      assert_response :not_found
      [ [ @other, @apps.first ], [ @worker, @apps.last ] ].each do |user, app|
        post path(action, app: app), params: body, headers: auth(user, app), as: :json
        assert_response :not_found
        assert_empty response.body
      end
    end
    assert_equal "pending", Cases.history(@a, @row.id).sole["status"]
    assert_empty Cases.history(@a, other.id)
  end

  test "payloads must be exact JSON without supplied identity, attachments, scopes, extra fields or unsafe versions" do
    @row = booked
    input = details
    [ { version: 2**53 }, { version: "0" }, { version: -1 }, { key: "" }, { key: "a/b" }, { key: "a" * 65 },
      { key: false }, { description: "  " }, { description: 7 }, { type: "服务" }, { photos: [] }, { attachment_ids: [] },
      { row_ids: [ @row.id ] }, { user_id: @buyer.id }, { status: "closed" } ].each do |args|
      reject(CREATE, input.merge(args), :bad_request)
    end
    reject(CREATE, input.except(:description), :bad_request)
    reject(CREATE, input.merge(description: "不能留电话 123-4567"))
    reject(CREATE, input.merge(description: "请" * 301))
    post path(CREATE), params: input, headers: @headers
    assert_response :bad_request
    post "#{path(CREATE)}?photo=one", params: input, headers: @headers, as: :json
    assert_response :bad_request
    row = submit_action(CREATE, input.merge(key: "A-_" + "f" * 61, type: "隐私安全"))
    [ { no: 12 }, { no: "2" }, { complaint_version: 0 }, { complaint_version: 2**53 }, { complaint_version: 1.0 },
      { photos: [] }, { key: input[:key] } ].each do |args|
      reject(WITHDRAW, cancellation(row).merge(args), :bad_request)
    end
  end

  test "demo mode never accepts either write" do
    @row = booked
    body = details
    claim = submit_action(CREATE, body)
    old = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "1"
    before = @row.reload.attributes
    [ [ CREATE, details("other") ], [ WITHDRAW, cancellation(claim) ] ].each do |action, payload|
      post path(action), params: payload, headers: @headers, as: :json
      assert_response :unprocessable_content
      assert_equal "demo_submission_blocked", response.parsed_body["code"]
    end
    assert_equal before, @row.reload.attributes
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "an ambiguous historic key or a state without its terminal event cannot yield another or a false receipt" do
    @row = booked
    input = details
    claim = submit_action(CREATE, input)
    data = @row.reload.details.deep_dup
    cases = data.fetch("complaints")
    cases[claim["no"]]["status"] = "closed"
    @row.update_column(:details, data)
    reject(CREATE, input)
    cases[claim["no"]]["status"] = "pending"
    cases["unverified"] = { "key" => cases[claim["no"]]["key"] }
    @row.update_column(:details, data)
    reject(CREATE, input)
  end

  test "a mismatched service receipt rolls back submission, withdrawal and both audit writes" do
    @row = booked
    input = details
    create = Cases.method(:request!)
    Cases.define_singleton_method(:request!) { |*args, **kw| create.call(*args, **kw).merge("version" => 5) }
    reject(CREATE, input)
    Cases.define_singleton_method(:request!, create)
    current = submit_action(CREATE, input)
    withdraw = Cases.method(:withdraw!)
    Cases.define_singleton_method(:withdraw!) { |*args, **kw| withdraw.call(*args, **kw).merge("order_no" => "invalid") }
    reject(WITHDRAW, cancellation(current))
    assert_equal "pending", Cases.history(@a, @row.id).sole["status"]
  ensure
    Cases.define_singleton_method(:request!, create) if create
    Cases.define_singleton_method(:withdraw!, withdraw) if withdraw
  end

  private

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(action, app: @apps.first, number: @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/#{action}"
  end

  def details(key = "arrival_case")
    { version: version, key: key, type: "服务过程", description: "麻烦核对陪诊员到院时间" }
  end

  def cancellation(row) = { version: row["version"], no: row["no"], complaint_version: row["complaint_version"] }
  def versioned(row) = { version: row["order_version"], no: row["no"], complaint_version: row["version"] }

  def submit_action(action, body, app: @apps.first)
    post path(action, app: app), headers: auth(@buyer, app), params: body, as: :json
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    result = response.parsed_body
    assert_equal %w[complaint_version no number status version], result.keys.sort
    assert_equal [ @row.order_no, version ], result.values_at("number", "version")
    assert_match BusinessNumber::FORMAT, result["no"]
    assert_equal [ result["status"], result["complaint_version"] ], @row.details.fetch("complaints").fetch(result["no"]).values_at("status", "version")
    result
  end

  def handle_complaint(no, step)
    task = Appointments::ComplaintCase.find!(@row.reload, no)
    Cases.handle!(@desk, @row.id, no: no, order_version: version, version: task.item["version"], step: step,
      checked: "1", reply: "已核对到院安排", internal_note: "核对院区排班", next_step: nil, refund_no: nil)
  end

  def reject(action, body, status = :conflict)
    before = @row.reload.attributes
    assert_no_difference("Log.count") do
      post path(action), params: body, headers: @headers, as: :json
      assert_response status
      assert_equal status == :conflict ? "complaint_unavailable" : "invalid_complaint", response.parsed_body["code"]
    end
    assert_equal before, @row.reload.attributes
  end
end
