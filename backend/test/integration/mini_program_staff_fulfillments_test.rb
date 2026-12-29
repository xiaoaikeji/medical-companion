require "test_helper"
require_relative "../support/mini_program_staff_orders"

class MiniProgramStaffFulfillmentsTest < ActionDispatch::IntegrationTest
  include MiniProgramStaffOrders

  Flow = Appointments::Fulfillment

  setup { prepare_staff }

  test "an original protected photo, the buyer's confirmation and the active worker's code are all required" do
    card = pass_card
    prepare_order(card: card, capture: true)
    assert_equal "confirmed", arrive["state"]
    assert_equal "scheduled", @row.status
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    assert_equal 1, @row.arrival_photos.count
    refute @row.arrival_photos.first.download.start_with?("\xFF\xD8".b)
    detail = staff_request(assignment)
    assert_equal "confirmed", detail.dig("arrival", "state")
    assert_equal %w[arrived_at blocked late_minutes report_at state], detail.fetch("arrival").keys.sort
    refute_match(/verification|photo|location|coordinates|lat"|lng"|note|code_tag/, response.body)
    value = read_code
    @capture = false
    assert_equal value, read_code
    assert_nil @row.fulfillment["started_at"]
    assert_equal 2, Log.where(action: "appointment.code_read").count
    @capture = true
    start_with(value)
    assert_equal "[FILTERED]", request.filtered_parameters["code"]
    assert_equal "in_service", @row.status
    assert_equal "started", @row.fulfillment["state"]
    assert_equal "confirmed", card.pass_entries.sole.state
    assert card.reload.activated_at
    assert_nil @row.fulfillment["verification"]
    assert_nil @row.fulfillment["code_tag"]
    assert_equal @row.fulfillment["started_at"].then { |s| Time.iso8601(s).utc.iso8601(3) }, staff_request(assignment)["started_at"]
    @capture = false
    reject_step("start", { version: version, code: value }, :not_found)
    buyer_request({ version: version, arrived: true }, :not_found)
    assert_equal 1, Log.where(action: "appointment.started").count
    travel 61.minutes
    @capture = true
    result = submit_step("completion", { version: version, feedback: nil })
    assert_finished(result)
    assert_equal "confirmed", card.pass_entries.sole.state
    assert_nil @row.completed_at
    assert_empty Fund.all
  end

  test "a correct code with an expired activation window preserves the review and does not consume the card" do
    card = pass_card(deadline: @at + 1.minute)
    prepare_order(card: card)
    travel 9.minutes
    arrive
    code = read_code
    result = staff_request("#{assignment}/start", { version: version, code: code }, status: :conflict)
    assert_equal "staff_action_unavailable", result["code"]
    assert @row.reload.fulfillment["pass_review"].present?
    assert_equal "scheduled", @row.status
    assert_nil @row.fulfillment["started_at"]
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    assert_equal 1, Log.where(action: "appointment.pass_review").count
    staff_request(assignment)
    refute_includes response.body, "pass_review"
  end

  test "exceptional arrival needs a decision, a rejected report can be replaced and review is not a start" do
    prepare_order
    @capture = true
    body = exception_input
    assert_equal "pending", submit_step("arrival", body)["state"]
    @capture = false
    buyer_request({ version: version, arrived: true }, :conflict)
    reject_step("start", { version: version, code: "000000" }, :conflict)
    reject_step("arrival", exception_input, :conflict)
    handle("reject")
    assert_equal "rejected", staff_request(assignment).dig("arrival", "state")
    refute_includes response.body, "虚构核实说明"
    assert_equal "pending", submit_step("arrival", exception_input)["state"]
    handle("approve", arrived_at: Time.zone.iso8601(@row.fulfillment["submitted_at"]))
    assert_equal "confirmed", staff_request(assignment).dig("arrival", "state")
    assert_nil @row.fulfillment["started_at"]
    start_with(read_code)
    assert_equal 1, Log.where(action: "appointment.started").count
  end

  test "the waiting period is enforced and an unresolved absence prevents code use" do
    prepare_order
    @capture = true
    arrive
    code = read_code
    submit_step("contact", { version: version, result: "unreachable" })
    reject_step("absence", { version: version }, :conflict)
    travel 30.minutes
    submit_step("absence", { version: version })
    assert_equal "reported", @row.fulfillment.dig("absence", "state")
    assert_equal "scheduled", @row.status
    @capture = false
    reject_step("start", { version: version, code: code }, :conflict)
    buyer_request({ version: version, arrived: true }, :conflict)
    handle("reached")
    start_with(code)
  end

  test "consecutive wrong attempts persist and a correct code during the pause cannot start" do
    prepare_order
    arrive
    code = read_code
    old = version
    wrong = code == "000000" ? "000001" : "000000"
    5.times do |i|
      result = staff_request("#{assignment}/start", { version: old, code: wrong }, status: i == 4 ? :too_many_requests : :unprocessable_content)
      assert_equal i == 4 ? "start_code_paused" : "invalid_start_code", result["code"]
      assert_equal i + 1, @row.reload.fulfillment.dig("verification", "failures")
    end
    assert_equal old + 5, version
    assert_equal 1, Log.where(action: "appointment.code_paused").count
    assert_equal code, read_code
    reject_step("start", { version: version, code: code }, :too_many_requests)
    travel 10.minutes
    start_with(code)
    assert_equal 1, Log.where(action: "appointment.started").count
  end

  test "neither a guessed role nor a foreign buyer can read the code and only an affirmative request is accepted" do
    prepare_order
    buyer_request({ version: version, arrived: true }, :conflict)
    arrive
    form = { version: version, arrived: true }
    [ {}, form.merge(arrived: false), form.merge(arrived: 1), form.merge(version: 2**53), form.merge(code: "123456"),
      form.merge(user_id: @buyer.id), form.merge(attempt_no: attempt) ].each { |body| buyer_request(body, :bad_request) }
    buyer_request(form, :conflict, app: @program, headers: @headers)
    other = headers_for(token_for(UserApp.for_app(@apps.first).find_by!(user: @other)))
    buyer_request(form, :not_found, headers: other)
    buyer_request(form, :unauthorized, headers: {})
    buyer_request(form.merge(version: version - 1), :conflict)
    assert_empty Log.where(action: "appointment.code_read")
    value = read_code
    [ value.to_i, value + "0", "", nil, true, {}, "abcdef" ].each do |bad|
      reject_step("start", { version: version, code: bad }, :bad_request)
    end
    reject_step("start", { version: version, code: value, arrived: true }, :bad_request)
    assert_nil @row.fulfillment.dig("verification", "failures")
    assert_equal 1, Log.where(action: "appointment.code_read").count
  end

  test "only current scope, current staff role and enabled accounts can change an accepted appointment" do
    old = ENV["STARTER_DEMO_MODE"]
    prepare_order
    body = exception_input
    reject_step("arrival", body, :unauthorized, headers: {})
    reject_step("arrival", body, :conflict, headers: headers_for(@token))
    reject_step("arrival", body, :conflict, headers: @buyer_headers, app: @apps.first)
    reject_step("arrival", body.merge(version: version - 1), :conflict)
    staff_request("#{assignment.sub(attempt, '111111111111')}/arrival", body, status: :not_found)
    ENV["STARTER_DEMO_MODE"] = "1"
    reject_step("arrival", body, :unprocessable_content)
    ENV["STARTER_DEMO_MODE"] = old
    switch(@token, "user")
    switch(@token)
    reject_step("arrival", body, :conflict)
    @headers = switch(token_for(@binding))
    @worker.update!(status: "disabled")
    reject_step("arrival", body, :forbidden)
    assert_empty @row.fulfillment
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "location, missing evidence, feedback, JSON fields and uploaded files are individually checked" do
    prepare_order
    body = exception_input
    [ body.merge(missing: []), body.merge(missing: %w[photo photo]), body.merge(reason: nil), body.merge(place: []),
      body.merge(note: ""), body.merge(note: "虚构隐私", missing: []), body.except(:reason), body.merge(at: "now"),
      body.merge(user_id: @worker.id), body.merge(photo_id: 1), body.merge(approval: true),
      body.merge(location: { lat: 91, lng: 1 }), body.merge(location: { lat: 0, lng: 200 }),
      body.merge(location: { lat: "0", lng: 1 }), body.merge(location: { lat: 0, lng: 1, accuracy: 1 }) ].each do |input|
      reject_step("arrival", input, :bad_request)
    end
    upload("arrival", normal_input, { photo: fixture_file_upload("storage.png", "image/jpeg") }, :unprocessable_content)
    assert_equal "invalid_staff_image", response.parsed_body["code"]
    upload("arrival", normal_input, { photo: image_file, user_id: "hidden" }, :bad_request)
    upload("arrival", normal_input.merge(reason: "other"), { photo: image_file }, :bad_request)
    assert_empty @row.reload.fulfillment
    assert_empty @row.arrival_photos
    assert_equal "pending", submit_step("arrival", body.merge(missing: [ "photo" ], location: { lat: 0, lng: 0 }))["state"]
    reject_step("contact", { version: version, result: "cancel" }, :bad_request)
    reject_step("absence", { version: version, result: true }, :bad_request)
    reject_step("completion", { version: version, feedback: [], photos: [] }, :bad_request)
  end

  test "a single feedback image uses the current service version and returns the saved attachment version" do
    prepare_order
    arrive
    previous = version
    start_with(read_code)
    travel 61.minutes
    upload("completion", { version: previous, feedback: nil }, { photos: [ image_file ] }, :conflict)
    assert_empty @row.reload.feedback_photos
    current = version
    @capture = true
    result = upload("completion", { version: current, feedback: "样本服务已完成" }, { photos: [ image_file ] })
    assert_receipt(result, current)
    assert_equal 1, @row.feedback_photos.count
    assert_finished(result)
  end

  test "early or absent feedback cannot finish, protected feedback is encrypted and never published to either party" do
    @service.update!(rules: @service.rules.merge("feedback_required" => true))
    prepare_order
    assert staff_request(assignment)["feedback_required"]
    arrive
    start_with(read_code)
    text = "虚构隐私反馈"
    reject_step("completion", { version: version, feedback: text }, :conflict)
    travel 61.minutes
    reject_step("completion", { version: version, feedback: nil }, :conflict)
    reject_step("completion", { version: version, feedback: [] }, :bad_request)
    previous = version
    upload("completion", { version: version, feedback: text }, { photos: [ image_file, image_file ] })
    assert_equal "[FILTERED]", request.filtered_parameters["payload"]
    result = response.parsed_body
    assert_receipt(result, previous)
    assert_finished(result)
    assert_equal 2, @row.feedback_photos.count
    assert_equal 1, @row.arrival_photos.count
    refute_equal @row.arrival_photos.first.blob.id, @row.feedback_photos.first.blob.id
    assert_not_equal text, @row.fulfillment["feedback"]
    assert_not_includes [ @row.details, Log.where(target_id: @row.id).pluck(:details), result ].to_json, text
    assert_raises(Patients::Denied) { Appointments::Completion.feedback(@a, @row.id, version: version) }
    reject_step("completion", { version: previous, feedback: text }, :conflict)
    assert_equal 1, Log.where(action: "appointment.submitted").count
  end

  test "withdrawal after image upload is rechecked before saving and the orphan is purged" do
    prepare_order
    callback = ->(_event) { MiniProgramSession.new(@program, @token).revoke! }
    assert_no_difference([ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ]) do
      ActiveSupport::Notifications.subscribed(callback, "service_upload.active_storage") do
        upload("arrival", normal_input, { photo: image_file }, :unauthorized)
      end
    end
    assert_empty @row.reload.fulfillment
    assert_empty Log.where(action: "appointment.checked_in")
  end

  test "a failed audit rolls back the final submission and purges its detached encrypted file" do
    prepare_order
    arrive
    start_with(read_code)
    travel 61.minutes
    original = @row.reload.attributes
    callback = ->(event) { raise Catalog::Error, "虚构隐私" if event.action == "appointment.submitted" }
    begin
      Log.set_callback(:create, :before, callback)
      assert_no_difference([ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ]) do
        upload("completion", { version: version, feedback: "虚构隐私" }, { photos: [ image_file ] }, :conflict)
      end
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_equal original, @row.reload.attributes
    @capture = true
    assert_finished(submit_step("completion", { version: version, feedback: "样本服务已完成" }))
  end

  private

  def prepare_order(card: nil, capture: false)
    staff_booking(card: card)
    @capture = capture
    staff_request(invitation) if capture
    accept_staff_order
    assert_equal "scheduled", @row.reload.status
    travel_to @at + 1.minute
  end

  def image_file = fixture_file_upload("cover.jpg", "image/jpeg")
  def normal_input = { version: version, note: "样本到场", location: { lat: 30, lng: 120 }, missing: [], reason: nil, place: nil }
  def exception_input = { version: version, note: "样本到场", location: nil, missing: %w[location photo], reason: "定位失败并禁拍", place: "示例服务台" }

  def buyer_request(body, status, app: @apps.first, headers: @buyer_headers)
    staff_request("appointments/#{@row.order_no}/start_code", body, app: app, headers: headers, status: status)
  end

  def read_code
    result = buyer_request({ version: version, arrived: true }, :ok)
    assert_equal %w[code number version], result.keys.sort
    assert_equal [ @row.order_no, version ], result.values_at("number", "version")
    assert_match(/\A[0-9]{6}\z/, result["code"])
    result["code"]
  end

  def upload(action, body, fields, status = :ok)
    post staff_path("#{assignment}/#{action}"), headers: @headers, params: fields.merge(payload: body.to_json)
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/虚构隐私|payload|photo_id|location|feedback|note|verification|taker_id/, response.body)
    response.parsed_body
  end

  def arrive
    before = version
    result = upload("arrival", normal_input, { photo: image_file })
    assert_equal [ "[FILTERED]", "[FILTERED]" ], request.filtered_parameters.values_at("payload", "photo")
    assert_receipt(result, before)
    result
  end

  def start_with(code)
    result = submit_step("start", { version: version, code: code })
    assert_equal "started", result["state"]
  end

  def handle(operation, **options)
    Flow.handle!(@desk, @row.id, version: version, operation: operation, checks: Flow::CHECKS[operation], note: "虚构核实说明", **options)
    @row.reload
  end

  def submit_step(action, body)
    result = staff_request("#{assignment}/#{action}", body)
    assert_receipt(result, body[:version])
    result
  end

  def assert_receipt(result, previous)
    assert_equal %w[attempt_no number state status version], result.keys.sort
    assert_equal [ @row.order_no, attempt, version, @row.status, @row.fulfillment["state"] ],
      result.values_at("number", "attempt_no", "version", "status", "state")
    assert_operator version, :>, previous
  end

  def reject_step(step, body, status, **options)
    original = @row.reload.attributes
    staff_request("#{assignment}/#{step}", body, status: status, **options)
    assert_equal original, @row.reload.attributes
  end

  def assert_finished(result)
    assert_equal [ "pending_completion", "submitted" ], result.values_at("status", "state")
    assert @row.fulfillment["ended_at"]
    assert_nil @row.completed_at
    staff_request(assignment, status: :not_found)
    assert_empty staff_request("staff/appointments")["items"]
    assert_equal 1, Log.where(action: "appointment.submitted").count
  end
end
