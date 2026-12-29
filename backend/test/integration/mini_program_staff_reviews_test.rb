require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class MiniProgramStaffReviewsTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival

  LIST = "staff/completed_orders"
  RECEIVED = "staff/reviews"
  SCAN = Appointments::ReviewDetection

  setup do
    travel_to Time.zone.local(2027, 1, 5, 8)
    prepare_appointments
    arrival_setup
    @channel = @apps.last
    @headers, @session = switch_person(@worker, @channel)
    @row = booked
  end

  test "the completed list starts at confirmation and exposes only receipt fields, including while resting" do
    assert_empty read(LIST)["items"]
    read(internal_read, :not_found)
    write(internal_path, submission, :not_found)
    finish_service(confirm: false)
    assert_empty read(LIST)["items"]
    read(internal_read, :not_found)
    confirm_completion
    @taker.update!(status: 4)
    assert_equal({ "items" => [ summary ], "next_before_id" => nil }, read(LIST))
    assert_empty read("#{LIST}?before_id=#{@row.id}")["items"]
    assert_equal [ summary ], read("#{LIST}?before_id=#{@row.id + 1}")["items"]
    assert_empty read(RECEIVED)["items"]
    assert_equal reference.merge("review_version" => 0, "status" => nil, "issues" => []), read(internal_read)
    assert_equal "已通过", write(internal_path, submission)["status"]
  end

  test "the cursor counts verified receipts, skipping unrelated or unconfirmed rounds between pages" do
    finish_service
    seed = @row.attributes.except("id")
    ids = Order.insert_all!(24.times.map do |i|
      seed.merge("order_no" => format("000000%06d", i), "idempotency_key" => "copy-#{i}")
    end).rows.flatten
    # Copies start out with another order's acceptance and are invisible.
    assert_equal [ summary ], read(LIST)["items"]
    valid = ids.excluding(ids.first, ids.last, ids[5])
    Order.where(id: valid).each do |order|
      order.assignment["accepted_scope"] = Appointments::PatientOrders.facts(order).assignment_key
      order.fulfillment["scope"] = Appointments::PatientOrders.fulfillment_scope(order)
      order.update_columns(details: order.details)
    end
    page = read(LIST)
    assert_equal valid.reverse.take(20), page["items"].pluck("id")
    assert_equal valid[1], page["next_before_id"]
    last = read("#{LIST}?before_id=#{page['next_before_id']}")
    assert_equal [ valid.first, @row.id ], last["items"].pluck("id")
    assert_nil last["next_before_id"]
  end

  test "staff role is required for the original device and app on every read and write" do
    finish_service
    publish
    UserApp.create!(user: @worker, app: @apps.first, openid: SecureRandom.hex)
    alternate = switch_person(@worker, @apps.first).first
    read(LIST, :unauthorized, headers: {})
    read(internal_read, :unauthorized, headers: alternate)
    read(RECEIVED, :conflict, headers: @headers.except("X-Role-Version"))
    write(appeal_path, claim, :conflict, headers: @headers.merge("X-Role-Version" => alternate["X-Role-Version"]))
    post route("session/role/user"), headers: @headers, as: :json, params: { role_version: @headers["X-Role-Version"] }
    assert_response :ok
    [ LIST, RECEIVED, internal_read, received_read ].each { |path| read(path, :conflict) }
    write(internal_path, submission, :conflict)
    write(appeal_path, claim, :conflict)
    @headers, @session = switch_person(@worker, @channel)
    assert_equal 1, read(RECEIVED)["items"].size
    @taker.update!(status: 3)
    assert_equal "role_changed", read(LIST, :conflict)["code"]
    write(appeal_path, claim, :conflict)
    write(internal_path, submission, :conflict)
    assert_nil review.appeal
    assert_equal 1, Review.count
  end

  test "no impersonation, round substitution, extra fields, duplicate parameters or malformed input" do
    finish_service
    publish
    wrong = wrong_attempt
    read("#{internal_path}?attempt_no=#{wrong}", :not_found)
    read("#{received_path}?attempt_no=#{wrong}", :not_found)
    read("#{internal_read}&attempt_no=#{attempt}", :bad_request)
    read(received_path, :bad_request)
    read("#{LIST}?before_id=0", :bad_request)
    read("#{RECEIVED}?taker_id=#{@taker.id}", :bad_request)
    write(internal_path, submission.merge(attempt_no: wrong), :not_found)
    write(appeal_path, claim.merge(attempt_no: wrong), :not_found)
    write(appeal_path, claim.merge(review_id: review.id + 1), :not_found)
    [ { attempt_no: attempt.to_i }, { version: "1" }, { review_version: -1 }, { rating: 0 }, { rating: 5.0 },
      { key: "bad key" }, { content: nil }, { photos: [] }, { direction: 1 }, { user_id: @worker.id } ].each do |bad|
      write(internal_path, submission.merge(bad), :bad_request)
    end
    [ { review_version: 0 }, { review_id: "1" }, { reason: " " }, { attachment_ids: [] } ].each do |bad|
      write(appeal_path, claim.merge(bad), :bad_request)
    end
    post route(internal_path), params: submission.to_json.sub("{", '{"rating":1,'), headers: @headers.merge("CONTENT_TYPE" => "application/json")
    assert_response :bad_request
    post route(internal_path), params: submission, headers: @headers
    assert_response :bad_request
    write("#{appeal_path}?other=1", claim, :bad_request)
    write(appeal_path, claim.merge(reason: "123 456-7"), :conflict)
    assert_nil review.appeal
    assert_equal 1, Review.count
  end

  test "demo permits reads but forbids both writes" do
    old = ENV["STARTER_DEMO_MODE"]
    finish_service
    publish
    ENV["STARTER_DEMO_MODE"] = "1"
    assert_equal 1, read(LIST)["items"].size
    assert_equal review.id, read(received_read)["review_id"]
    assert_equal "demo_submission_blocked", write(internal_path, submission, :unprocessable_content)["code"]
    assert_equal "demo_submission_blocked", write(appeal_path, claim, :unprocessable_content)["code"]
    assert_nil review.appeal
    assert_equal 1, Review.count
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "an internal review has no public content, score or identity and is corrected only after rejection" do
    finish_service
    first = submission.merge(content: "  内部记录  ")
    write(internal_path, first.merge(version: first[:version] - 1), :conflict)
    write(internal_path, first.merge(review_version: 1), :conflict)
    result = write(internal_path, first)
    assert_equal [ "[FILTERED]", "[FILTERED]" ], request.filtered_parameters.values_at("key", "content")
    assert_equal reference.merge("review_version" => 1, "status" => "待检测", "issues" => []), result
    assert_equal result, read(internal_read)
    assert_no_difference("Log.count") { assert_equal result, write(internal_path, first.merge(content: "内部记录")) }
    write(internal_path, first.merge(content: "变更"), :conflict)
    write(internal_path, first.merge(rating: 5), :conflict)
    write(internal_path, submission.merge(review_version: 1, key: "second"), :conflict)
    verdict("reject", 2)
    assert_equal [ "检测异常", [ "文字" ] ], read(internal_read).values_at("status", "issues")
    corrected = submission.merge(review_version: 1, key: "second")
    assert_equal "已通过", write(internal_path, corrected)["status"]
    assert_equal 2, read(internal_read)["review_version"]
    write(internal_path, first, :conflict)
    write(internal_path, submission.merge(review_version: 2, key: "third"), :conflict)
    assert_empty read(RECEIVED)["items"]
    read(received_read, :not_found)
    assert_empty Appointments::Reviews.public_entries(@taker.id)
    assert_equal [ 2 ], Review.pluck(:direction)
  end

  test "only the current public edition is returned and a single appeal survives edits, hiding and replay" do
    finish_service
    publish(content: "首版公开文字")
    assert_empty read(RECEIVED)["items"]
    read(received_read, :not_found)
    write(appeal_path, claim, :conflict)
    verdict("pass", 1)
    shown = read(received_read)
    assert_equal reference.merge("review_id" => review.id, "review" => {
      "rating" => 4, "version" => 1, "content" => "首版公开文字", "photo_count" => 0
    }, "appeal" => nil), shown
    assert_equal [ summary.merge(shown) ], read(RECEIVED)["items"]
    original = claim
    write(appeal_path, original.merge(version: original[:version] - 1), :conflict)
    write(appeal_path, original.merge(review_version: 2), :conflict)
    receipt = write(appeal_path, original)
    assert_equal "[FILTERED]", request.filtered_parameters["reason"]
    assert_equal "pending", receipt.dig("appeal", "status")
    assert_no_difference("Log.count") { assert_equal receipt, write(appeal_path, original) }
    write(appeal_path, original.merge(reason: "另一理由"), :conflict)
    decide("accept")
    publish(version: 1, key: "revision", content: "新版公开文字")
    assert_nil read(received_read)["review"]
    assert_equal "processing", read(RECEIVED)["items"].sole.dig("appeal", "status")
    verdict("pass", 1)
    edited = read(received_read)
    assert_equal [ "新版公开文字", 2, 1 ], [ edited.dig("review", "content"), edited.dig("review", "version"), edited.dig("appeal", "version") ]
    write(appeal_path, claim, :conflict)
    decide("hide")
    visible = read(received_read)
    assert_nil visible["review"]
    assert_equal [ "closed", "已核实处理" ], visible["appeal"].values_at("status", "reply")
    assert_equal [ summary.merge(visible) ], read(RECEIVED)["items"]
    assert_equal visible["appeal"], write(appeal_path, original)["appeal"]
    assert_equal 1, Log.where(action: "appointment.review_appealed").count
  end

  test "existing images are counted without granting file access or being removed by a text retry" do
    finish_service
    publish(photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ])
    verdict("pass", 1)
    assert_equal({ "version" => 1, "rating" => 4, "content" => nil, "photo_count" => 1 }, read(received_read)["review"])
    Appointments::Reviews.submit!(@session, @row.id, direction: 2, key: "photo", rating: 4, version: 0,
      photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ])
    verdict("reject", 2)
    assert_equal [ "第 1 张图片" ], read(internal_read)["issues"]
    write(internal_path, submission.merge(review_version: 1), :conflict)
    assert_equal 1, Review.find_by!(direction: 2).photos.count
  end

  test "an inconsistent state is not published and a mismatched service result rolls back both writes" do
    finish_service
    publish
    fail_receipt(Appointments::Reviews, { status: "已隐藏" }) do
      write(internal_path, submission, :conflict)
    end
    assert_equal [ 1 ], Review.pluck(:direction)
    fail_receipt(Appointments::ReviewAppeal, { "status" => "closed" }) do
      write(appeal_path, claim, :conflict)
    end
    assert_nil review.appeal
    assert_equal 0, Log.where(action: "appointment.review_appealed").count
    @row.reload.details.dig("review_controls", "1", "history", 0, "checks")["text"] = "pending"
    @row.update_columns(details: @row.details)
    read(received_read, :conflict)
    read(RECEIVED, :conflict)
    write(appeal_path, claim, :conflict)
    assert_nil review.appeal
  end

  test "a verified final segment replaces the assignee, while a manual note or a broken receipt cannot authorize anyone" do
    finish_service
    original = @headers
    other = Taker.create!(area: @area, user: @other, name: "陆雪", nickname: "小陆", phone: "13900000223", status: 1)
    @headers, @session = switch_person(@other, @apps.first)
    @channel = @apps.first
    @row.reload.details["commission_payee_id"] = @other.id
    @row.assignment["handover"] = { "status" => "requested" }
    @row.update_columns(details: @row.details)
    assert_empty read(LIST)["items"]
    read(internal_read, :not_found)
    @row.assignment["handover"] = verified_handover(other)
    @row.update_columns(details: @row.details)
    publish
    assert_equal 1, read(LIST)["items"].size
    assert_equal 1, read(RECEIVED)["items"].size
    old_channel, @channel = @channel, @apps.last
    assert_empty read(LIST, headers: original)["items"]
    assert_empty read(RECEIVED, headers: original)["items"]
    read(received_read, :not_found, headers: original)
    write(appeal_path, claim, :not_found, headers: original)
    write(internal_path, submission, :not_found, headers: original)
    @channel = old_channel
    write(appeal_path, claim)
    write(internal_path, submission)
    assert_equal [ other.id ], Review.distinct.pluck(:taker_id)
    @row.reload.assignment["handover"]["segments"].last["ended_at"] = @at.iso8601
    @row.update_columns(details: @row.details)
    assert_empty read(LIST)["items"]
    assert_empty read(RECEIVED)["items"]
    read(internal_read, :not_found)
    read(received_read, :not_found)
  end

  private

  # Exercise the real staff proof instead of AppointmentWorker's stand-in.
  def as_worker(*) = yield
  def route(path, app = @channel) = "/api/apps/wechat/#{app.appid}/#{path}"
  def internal_path = "#{LIST}/#{@row.order_no}/review"
  def received_path = "#{RECEIVED}/#{@row.order_no}"
  def appeal_path = "#{received_path}/appeal"
  def attempt = @row.assignment.fetch("attempt_no")
  def wrong_attempt = attempt.reverse == attempt ? attempt.tr("0123456789", "1234567890") : attempt.reverse
  def internal_read = "#{internal_path}?attempt_no=#{attempt}"
  def received_read = "#{received_path}?attempt_no=#{attempt}"
  def review = Review.find_by!(order_id: @row.id, direction: 1)

  def reference
    @row.reload
    { "number" => @row.order_no, "attempt_no" => attempt, "version" => @row.lock_version }
  end

  def summary
    reference.merge("id" => @row.id, "service_name" => @service.name, "completed_at" => @row.completed_at.utc.iso8601(3))
  end

  def submission
    { attempt_no: attempt, version: @row.reload.lock_version, review_version: 0, key: "initial", rating: 4 }
  end

  def claim
    { attempt_no: attempt, version: @row.reload.lock_version, review_id: review.id, review_version: review.version, reason: "申请复核说明" }
  end

  def switch_person(user, app)
    binding = UserApp.for_app(app).find_by!(user: user)
    token = MiniProgramSession.issue!(binding)[:token]
    headers = { "Authorization" => "Bearer #{token}" }
    get route("session/role", app), headers: headers
    assert_response :ok
    post route("session/role/staff", app), headers: headers, params: { role_version: response.parsed_body["role_version"] }, as: :json
    assert_response :ok
    version = response.parsed_body.fetch("role_version")
    [ headers.merge("X-Role-Version" => version), MiniProgramRole::StaffSession.new(app: app, token: token, role_version: version) ]
  end

  def finish_service(confirm: true)
    travel_to @at + 10.minutes
    confirmed(@row)
    verify(@row, read_code(@row))
    travel_to @at + 5.hours
    Appointments::Completion.submit!(@session, @row.id, **current(@row.reload))
    @row.reload
    confirm_completion if confirm
  end

  def confirm_completion
    Appointments::Completion.confirm!(@a, @row.id, version: @row.reload.lock_version)
    @row.reload
  end

  def read(path, status = :ok, headers: @headers)
    get route(path), headers: headers
    checked(status)
  end

  def write(path, input, status = :ok, headers: @headers)
    post route(path), params: input, headers: headers, as: :json
    checked(status)
  end

  def checked(status)
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_no_match(/王明华|1300000|郑小秋|青松医院|西湖区|内部记录|申请复核说明|内部依据|patient|user_id|openid|attachment_ids/, response.body)
    response.parsed_body unless response.body.empty?
  end

  def publish(**args)
    Appointments::Reviews.submit!(@a, @row.id, **{ version: 0, direction: 1, rating: 4, key: "buyer" }.merge(args))
  end

  def decide(step)
    row = review
    Appointments::ReviewCases.handle!(@desk, @row.id, review_id: row.id, version: row.version, order_version: @row.reload.lock_version,
      checked: "1", step: step, no: row.appeal.fetch("no"), original_version: 1, basis: "内部依据", reply: "已核实处理", privacy: "1")
  end

  def verdict(outcome, direction)
    jobs = []
    client = Object.new
    client.define_singleton_method(:submit) { |**job| jobs << job }
    client.define_singleton_method(:verify) { |data| data }
    adapter = SCAN.singleton_class
    original = adapter.instance_method(:adapter)
    adapter.define_method(:adapter) { client }
    assert_equal 1, SCAN.dispatch(Review.find_by!(order: @row, direction: direction).id)
    assert_equal :recorded, SCAN.receive!(jobs.sole.slice(:app_id, :ticket).merge(outcome: outcome, reference: "checked"))
  ensure
    adapter.define_method(:adapter, original)
    adapter.send(:private, :adapter)
  end

  def fail_receipt(service, changes)
    method = service == Appointments::Reviews ? :submit! : :request!
    original = service.method(method)
    service.define_singleton_method(method) { |*args, **kw| original.call(*args, **kw).merge(changes) }
    yield
  ensure
    service.define_singleton_method(method, original)
  end

  def verified_handover(other)
    data = @row.fulfillment
    split = (Time.iso8601(data["started_at"]) + 1.hour).iso8601(6)
    segments = [
      { "taker_id" => @taker.id, "user_id" => @worker.id, "started_at" => data["started_at"], "ended_at" => split },
      { "taker_id" => other.id, "user_id" => @other.id, "started_at" => split, "ended_at" => data["ended_at"] }
    ]
    receipt = Log.record!(actor: @desk, target: @row, category: "appointment", action: "appointment.handover",
      details: { segments_digest: Appointments::Checkout.fingerprint(segments.map(&:values).to_json) })
    { "status" => "verified", "attempt_no" => data["attempt_no"], "segments" => segments,
      "reviewer_id" => @desk.id, "event_id" => receipt.id, "evidence" => "已核实际起止" }
  end
end
