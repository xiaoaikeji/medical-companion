require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramAppointmentReviewsTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.zone.local(2026, 12, 13, 9) }
  include AppointmentService

  Flow = Appointments::Reviews
  Scan = Appointments::ReviewDetection
  Finish = Appointments::Completion

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 1 })
  end

  test "stars publish once and an edit needs the current pair of versions, not just the latest order" do
    complete_order
    first = input
    result = submit_review(first)
    assert_equal [ 1, "已公开", 0, 5 ], result.values_at("review_version", "status", "edits", "rating")
    assert_equal "5 星 · 1 条", score
    assert_no_difference("Log.count") do
      assert_equal result, submit_review(first.merge(content: "  "), app: @apps.last)
    end
    edit = input("edit", rating: 4)
    reject(edit.merge(review_version: 0))
    reject(edit.merge(version: first[:version]))
    reject(first.merge(rating: 3))
    reject(first.merge(content: "新增说明"))
    reject(first.merge(review_version: 2))
    reject(first.merge(version: version, review_version: result["review_version"]))
    updated = submit_review(edit)
    assert_equal [ 2, "已公开", 1, 4 ], updated.values_at("review_version", "status", "edits", "rating")
    assert_equal updated, submit_review(edit)
    reject(edit.merge(version: version, review_version: updated["review_version"]))
    reject(first)
    reject(input("again"))
    assert_equal "4 星 · 1 条", score
    assert_equal 1, Review.count
    assert_equal 1, Log.where(action: "appointment.review_changed").count
    get path, headers: auth
    assert_response :ok
    assert_equal 2, response.parsed_body.fetch("version")
    assert_equal 4, response.parsed_body.dig("review", "rating")
  end

  test "text is trimmed and screened before publication, not included in the receipt or request log" do
    complete_order
    body = input.merge(content: "  复诊流程安排得很周到  ")
    logged = []
    record = ->(event) { logged << event.payload[:params] }
    result = ActiveSupport::Notifications.subscribed(record, "start_processing.action_controller") do
      submit_review(body)
    end
    assert_equal "待检测", result["status"]
    [ logged.sole, request.filtered_parameters ].each do |params|
      assert_equal [ "[FILTERED]", "[FILTERED]" ], params.values_at("key", "content")
    end
    [ body[:key], body[:content].strip ].each do |value|
      assert_not_includes @row.reload.details.to_json, value
      assert_not_includes Log.pluck(:details).to_json, value
      assert_not_includes response.body, value
    end
    assert_equal body[:content].strip, Flow.mine(@a, @row.id, direction: 1)[:content]
    assert_equal result, submit_review(body.merge(content: body[:content].strip))
    assert_nil score
    reject(input("premature"))
    assert_equal :pending, Scan.dispatch(review.id)
    verdict("pass")
    assert_equal "已公开", submit_review(body)["status"]
    assert_equal "5 星 · 1 条", score
    assert_equal 1, Log.where(action: "appointment.review_added").count
  end

  test "correction after a rejected edit uses the same single edit chance, ignores obsolete keys and replaces the old score" do
    complete_order
    submit_review(input)
    travel 23.hours
    edit = input("edit", rating: 3).merge(content: "反馈有待改进")
    assert_equal "待检测", submit_review(edit)["status"]
    assert_nil score
    verdict("reject")
    rejected = submit_review(edit)
    assert_equal [ "检测异常", 1, 2 ], rejected.values_at("status", "edits", "review_version")
    travel 2.hours
    corrected = submit_review(input("fixed", rating: 4))
    assert_equal [ "已公开", 1, 3 ], corrected.values_at("status", "edits", "review_version")
    reject(edit)
    reject(input("edit", rating: 4))
    reject(input("new"))
    assert_equal "4 星 · 1 条", score
  end

  test "an identical retry remains hidden after a successful check until an authorized restore" do
    complete_order
    body = input.merge(content: "请核对接送安排")
    submit_review(body)
    moderate("hide")
    verdict("pass")
    assert_equal "已隐藏", submit_review(body)["status"]
    assert_nil score
    moderate("restore")
    assert_equal "已公开", submit_review(body)["status"]
    assert_equal "5 星 · 1 条", score
  end

  test "a first review is unavailable at its deadline, with no default score" do
    complete_order
    travel_to Time.iso8601(@row.reload.fulfillment.fetch("review_due_at"))
    reject(input)
    assert_nil score
  end

  test "the edit deadline is exclusive but a retry of the current text is still just a receipt" do
    complete_order
    body = input
    first = submit_review(body)
    travel_to Time.iso8601(review.control.fetch("edit_until"))
    reject(input("changed"))
    assert_equal first, submit_review(body)
  end

  test "an existing image may not silently disappear through the text interface" do
    complete_order
    body = input
    original = Flow.submit!(@a, @row.id, direction: 1, version: 0, key: body[:key], rating: body[:rating],
      photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ])
    verdict("pass")
    reject(body)
    reject(input("new"))
    assert_equal original[:photos], Flow.mine(@b, @row.id, direction: 1)[:photos]
    assert_equal original[:photos], review.photos_attachments.ids
    assert_equal "5 星 · 1 条", score
  end

  test "only the authenticated original buyer can rate a completed order and never a supplement directly" do
    pending_completion(extra: true)
    post path, headers: auth, params: input, as: :json
    assert_response :not_found
    Finish.confirm!(@a, @row.id, version: version)
    post path, params: input, as: :json
    assert_response :unauthorized
    post path(@apps.last), headers: auth, params: input, as: :json
    assert_response :unauthorized
    [ [ @worker, @apps.last ], [ @other, @apps.first ] ].each do |person, app|
      post path(app), headers: auth(person, app), params: input, as: :json
      assert_response :not_found
      assert_empty response.body
    end
    [ @segment.order_no, "0101" ].each do |number|
      post path(number: number), headers: auth, params: input, as: :json
      assert_response :not_found
    end
    assert_equal 0, Review.count
    submit_review(input, app: @apps.last)
    assert_equal [ @row.id, 1, @worker.id ], review.values_at(:order_id, :direction, :worker_id)
    assert_equal 1, Review.count
  end

  test "only exact JSON and bounded integer inputs are admitted, without photos, identity or control fields" do
    complete_order
    body = input
    [ { version: -1 }, { version: "1" }, { version: 2**53 }, { review_version: -1 }, { review_version: 2**53 },
      { review_version: 0.0 }, { rating: 0 }, { rating: 6 }, { rating: 1.0 }, { rating: false }, { rating: "1" },
      { key: "first!" }, { key: "x" * 65 }, { key: "" }, { key: nil }, { content: [] }, { content: nil },
      { user_id: @buyer.id }, { direction: 2 }, { keep: [] }, { photos: [] }, { status: "已公开" } ].each do |extra|
      reject(body.merge(extra), :bad_request)
    end
    reject(body.except(:review_version), :bad_request)
    post path, headers: auth, params: body
    assert_response :bad_request
    post "#{path}?direction=1", headers: auth, params: body, as: :json
    assert_response :bad_request
    result = submit_review(body.merge(rating: 1, key: "B-_" + "x" * 61, content: ""))
    assert_equal 1, result["rating"]
    assert_nil review.content
  end

  test "demo mode blocks submission and leaves the original untouched" do
    complete_order
    before = @row.reload.attributes
    old = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "1"
    post path, headers: auth, params: input, as: :json
    assert_response :unprocessable_content
    assert_equal "demo_submission_blocked", response.parsed_body["code"]
    assert_equal before, @row.reload.attributes
    assert_equal 0, Review.count
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "a mismatch between the stored review and the original order cannot be replayed or overwritten" do
    complete_order
    data = input
    submit_review(data)
    current = input("other", rating: 4)
    review.update_column(:rating, 3)
    reject(data)
    reject(current)
    assert_equal 3, review.rating
  end

  test "an inconsistent service return rolls back the review, its score, follow-up and audit" do
    complete_order
    original = Flow.method(:submit!)
    Flow.define_singleton_method(:submit!) { |*args, **kw| original.call(*args, **kw).merge(status: "已隐藏") }
    reject(input("receipt", rating: 1))
    assert_nil score
    assert_nil @row.reload.details["review_controls"]
  ensure
    Flow.define_singleton_method(:submit!, original) if original
  end

  private

  def pending_completion(extra: false)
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

  def complete_order
    pending_completion
    Finish.confirm!(@a, @row.id, version: version)
  end

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(app = @apps.first, number: @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/review"
  end

  def input(key = "visit-review", rating: 5)
    { version: version, review_version: @row.details.dig("review_controls", "1", "version") || 0, key: key, rating: rating }
  end

  def review = Review.find_by!(order_id: @row.id, direction: 1)
  def score = Review.scores([ @taker.id ])[@taker.id]

  def submit_review(body, app: @apps.first)
    post path(app), params: body, headers: auth(@buyer, app), as: :json
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    result = response.parsed_body
    assert_equal %w[edits number rating review_version status version], result.keys.sort
    assert_equal [ @row.order_no, version ], result.values_at("number", "version")
    row = review
    assert_equal [ row.version, row.rating, row.label, row.control["edits"] ], result.values_at("review_version", "rating", "status", "edits")
    result
  end

  def reject(body, status = :conflict)
    before = @row.reload.attributes
    assert_no_difference([ "Review.count", "Log.count" ]) do
      post path, params: body, headers: auth, as: :json
      assert_response status
      assert_equal status == :conflict ? "review_unavailable" : "invalid_review", response.parsed_body["code"]
    end
    assert_equal before, @row.reload.attributes
  end

  def verdict(outcome)
    jobs = []
    client = Object.new
    client.define_singleton_method(:submit) { |**job| jobs << job }
    client.define_singleton_method(:verify) { |data| data }
    adapter = Scan.singleton_class
    original = adapter.instance_method(:adapter)
    adapter.define_method(:adapter) { client }
    assert_equal 1, Scan.dispatch(review.id)
    assert_equal :recorded, Scan.receive!(jobs.sole.slice(:app_id, :ticket).merge(outcome: outcome, reference: "checked"))
  ensure
    adapter.define_method(:adapter, original)
    adapter.send(:private, :adapter)
  end

  def moderate(step)
    row = review
    Flow.moderate!(@desk, @row.id, review_id: row.id, order_version: version, version: row.version,
      step: step, checked: "1", reason: "已核实评价隐私")
  end
end
