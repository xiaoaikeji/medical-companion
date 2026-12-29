require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramAppointmentFeedbackTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.zone.local(2026, 12, 13, 9) }
  include AppointmentService
  include ActiveRecord::Assertions::QueryAssertions

  Cases = Appointments::Complaint

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 1 })
  end

  def headers_for(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def complete_order
    serving(cash: true)
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    travel 1.hour
    Appointments::Completion.confirm!(@a, @row.id, version: version)
  end

  def review_path(app = @apps.first, number = @row.order_no)
    api_mini_program_appointment_review_path(app.appid, number)
  end

  def complaints_path(app = @apps.first, number = @row.order_no)
    api_mini_program_appointment_complaints_path(app.appid, number)
  end

  def assert_iso(value)
    assert_match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z\z/, value)
  end

  def read_only(path, app = @apps.first)
    headers = headers_for(@buyer, app)
    assert_no_queries_match(/\A\s*(INSERT|UPDATE|DELETE)\b/i) do
      get path, headers: headers
    end
  end

  test "review reads unreviewed and submitted buyer review without internal fields" do
    serving(cash: true)
    get review_path, headers: headers_for(@buyer, @apps.first)
    assert_response :not_found
    assert_empty response.body

    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    travel 1.hour
    Appointments::Completion.confirm!(@a, @row.id, version: version)

    read_only(review_path)
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    unreviewed = response.parsed_body
    assert_equal %w[due_at number review version], unreviewed.keys.sort
    assert_equal @row.order_no, unreviewed["number"]
    assert_equal 0, unreviewed["version"]
    assert_iso unreviewed["due_at"]
    assert_nil unreviewed["review"]

    get review_path(@apps.last), headers: headers_for(@buyer, @apps.last)
    assert_response :ok
    assert_equal unreviewed, response.parsed_body

    get review_path(@apps.first), headers: headers_for(@other, @apps.first)
    assert_response :not_found
    assert_empty response.body

    as_worker { Appointments::Reviews.submit!(@session, @row.id, version: 0, direction: 2, rating: 3, key: "staff") }
    read_only(review_path)
    assert_equal unreviewed, response.parsed_body
    Appointments::Reviews.submit!(@a, @row.id, version: 0, direction: 1, rating: 5, key: "first")

    read_only(review_path)
    assert_response :ok
    submitted = response.parsed_body
    assert_equal %w[due_at number review version], submitted.keys.sort
    assert_equal @row.order_no, submitted["number"]
    assert_operator submitted["version"], :>, 0
    assert_iso submitted["due_at"]

    review = submitted["review"]
    assert_equal %w[content edit_until edits issues message photo_count rating status], review.keys.sort
    assert_equal 5, review["rating"]
    assert_equal 0, review["edits"]
    assert_equal 0, review["photo_count"]
    assert_equal "已公开", review["status"]
    assert_instance_of Array, review["issues"]
    assert_nil review["content"]
    assert(review["message"].nil? || review["message"].is_a?(String))
    assert_iso review["edit_until"] unless review["edit_until"].nil?
  end

  test "complaints read empty and withdrawn history without internal fields" do
    complete_order

    read_only(complaints_path)
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    assert_equal({ "number" => @row.order_no, "items" => [] }, response.parsed_body)

    get complaints_path(@apps.first), headers: headers_for(@other, @apps.first)
    assert_response :not_found
    assert_empty response.body

    claim = Cases.request!(@a, @row.id, version: version, key: "first", type: "服务过程", description: "希望核对到场时间")
    Cases.withdraw!(@b, @row.id, no: claim["no"], order_version: version, version: claim["version"])

    read_only(complaints_path(@apps.last), @apps.last)
    assert_response :ok
    body = response.parsed_body
    assert_equal %w[items number], body.keys.sort
    assert_equal @row.order_no, body["number"]
    assert_equal 1, body["items"].size

    item = body["items"].first
    assert_equal %w[closed_at description no order_version resolve_by respond_by status submitted_at type updates version withdrawn_at],
      item.keys.sort
    assert_equal claim["no"], item["no"]
    assert_equal "服务过程", item["type"]
    assert_equal "withdrawn", item["status"]
    assert_equal "希望核对到场时间", item["description"]
    assert_kind_of Integer, item["version"]
    assert_kind_of Integer, item["order_version"]
    assert_iso item["submitted_at"]
    assert_iso item["respond_by"]
    assert_iso item["resolve_by"]
    assert_iso item["withdrawn_at"]
    assert_nil item["closed_at"]

    updates = item["updates"]
    assert_not_empty updates
    updates.each do |entry|
      assert_equal %w[at next_step reply step], entry.keys.sort
      assert_iso entry["at"]
      assert(entry["reply"].nil? || entry["reply"].is_a?(String))
      assert(entry["next_step"].nil? || entry["next_step"].is_a?(String))
    end
    last_update = updates.last
    assert_equal "withdrawn", last_update["step"]
    assert_nil last_update["reply"]
    assert_nil last_update["next_step"]
  end

  test "rejects query body invalid numbers unauthenticated and wrong app requests" do
    complete_order
    headers = headers_for(@buyer, @apps.first)

    [ review_path, complaints_path ].each do |path|
      get path, params: { direction: "2" }, headers: headers
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]

      get path, headers: headers.merge("Content-Type" => "application/json"), env: { "RAW_POST_DATA" => '{"x":1}' }
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]

      get path
      assert_response :unauthorized
    end

    get review_path(@apps.last), headers: headers
    assert_response :unauthorized
    get complaints_path(@apps.last), headers: headers
    assert_response :unauthorized

    %w[abc 123 999999999999].each do |number|
      get review_path(@apps.first, number), headers: headers
      assert_response :not_found
      assert_empty response.body

      get complaints_path(@apps.first, number), headers: headers
      assert_response :not_found
      assert_empty response.body
    end
  end
end
