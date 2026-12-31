require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/receipt_task_checks"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol].each do |file|
  require_relative "../support/#{file}"
end
require_relative "../support/appointment_service"

class MiniProgramAppointmentSupplementsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include ReceiptTaskChecks
  include AppointmentService

  test "reads unpaid and paid supplements across apps, isolates accounts and wrong parents, and strips private fields" do
    serving(cash: true)
    extra = reserve
    own = headers_for(@buyer, @apps.first)
    linked = headers_for(@buyer, @apps.last)
    other = headers_for(@other, @apps.first)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get list_path(@row), headers: own
      assert_response :ok
      assert_includes response.headers["Cache-Control"], "no-store"
      %w[snapshot checkout patient phone prepay_id transaction_id lock_version order_no].each do |leaked|
        refute_includes response.body, leaked
      end

      body = response.parsed_body
      assert_equal %w[items next_before_id], body.keys.sort
      assert_nil body["next_before_id"]
      assert_equal [ {
        "id" => extra.id,
        "parent_number" => @row.order_no,
        "number" => extra.order_no,
        "minutes" => 60,
        "status" => extra.status,
        "payment_status" => extra.payment_label_key,
        "refund_status" => extra.refund_status,
        "amount_due" => extra.amount_due,
        "counted" => false,
        "extension_review" => false,
        "scheduled_at" => extra.scheduled_at&.utc&.iso8601(3),
        "created_at" => extra.created_at.utc.iso8601(3)
      } ], body["items"]

      get detail_path(extra), headers: own
      assert_response :ok
      assert_equal body["items"].first.merge(
        "version" => extra.lock_version,
        "paid" => 0,
        "refunded" => 0,
        "completed_at" => nil,
        "payment_started" => false
      ), response.parsed_body

      get list_path(@row, app: @apps.last), headers: linked
      assert_response :ok
      assert_equal [ extra.id ], response.parsed_body["items"].pluck("id")

      get detail_path(extra, app: @apps.last), headers: linked
      assert_response :ok
      assert_equal extra.order_no, response.parsed_body["number"]

      get list_path(@row), headers: other
      assert_response :not_found
      get detail_path(extra), headers: other
      assert_response :not_found

      get list_path(extra), headers: own
      assert_response :not_found
      get detail_path(@row), headers: own
      assert_response :not_found
      get api_mini_program_appointment_supplement_path(@apps.first.appid, @row.order_no, "000000000000"),
        headers: own
      assert_response :not_found
    end

    settle(extra, setup: false)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get list_path(@row), headers: own
      assert_response :ok
      assert_equal [ "paid", true, false ],
        response.parsed_body["items"].first.values_at("payment_status", "counted", "extension_review")

      get detail_path(extra), headers: own
      assert_response :ok
      assert_equal [ extra.reload.lock_version, extra.reported_paid, true, false ],
        response.parsed_body.values_at("version", "paid", "counted", "extension_review")
      assert_equal true, response.parsed_body["payment_started"]
      refute_includes response.body, extra.payment_no
    end
  end

  test "supports before_id pagination and rejects bad queries or corrupted rows" do
    serving(cash: true)
    first = settle(reserve, setup: false)
    second = reserve

    get list_path(@row), params: { before_id: second.id.to_s }, headers: headers_for(@buyer, @apps.first)
    assert_response :ok
    assert_equal [ first.id ], response.parsed_body["items"].pluck("id")
    assert_nil response.parsed_body["next_before_id"]

    first.update_columns(details: first.details.merge("extension_state" => "unknown"))
    get detail_path(first), headers: headers_for(@buyer, @apps.first)
    assert_response :conflict

    get list_path(@row), params: { user_id: @other.id }, headers: headers_for(@buyer, @apps.first)
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    get detail_path(second), params: { extra: "1" }, headers: headers_for(@buyer, @apps.first)
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    get detail_path(second), headers: headers_for(@buyer, @apps.first), env: { "RAW_POST_DATA" => '{"x":1}' }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    second.update_columns(details: second.details.merge("extra_minutes" => 0))
    get list_path(@row), headers: headers_for(@buyer, @apps.first)
    assert_response :conflict
    assert_equal "appointment_mismatch", response.parsed_body["code"]

    get detail_path(second), headers: headers_for(@buyer, @apps.first)
    assert_response :conflict
    assert_equal "appointment_mismatch", response.parsed_body["code"]
  end

  test "enforces numeric parent linkage and rejects missing or wrong-app credentials" do
    serving(cash: true)
    extra = reserve

    get list_path(@row)
    assert_response :unauthorized
    get detail_path(extra)
    assert_response :unauthorized
    get list_path(@row), headers: headers_for(@buyer, @apps.last)
    assert_response :unauthorized

    extra.update_columns(checkout: extra.checkout.merge("parent_id" => @row.id.to_s))
    get list_path(@row), headers: headers_for(@buyer, @apps.first)
    assert_response :ok
    assert_equal({ "items" => [], "next_before_id" => nil }, response.parsed_body)

    get detail_path(extra), headers: headers_for(@buyer, @apps.first)
    assert_response :not_found
  end

  test "recorded payment after service ended does not buy extra time" do
    serving
    extra = reserve
    start(extra)
    @row.reload.update!(status: "pending_completion",
      details: @row.details.deep_merge("fulfillment" => { "ended_at" => Time.current.iso8601 }))
    notify(extra, data(extra))
    assert_response :success

    get detail_path(extra), headers: headers_for(@buyer, @apps.first)
    assert_response :ok
    assert_equal [ "paid", 5000, false, true ],
      response.parsed_body.values_at("payment_status", "paid", "counted", "extension_review")
    assert_equal 0, ledger.minutes
  end

  test "payment past the deadline is not yet reconciled" do
    serving
    extra = reserve
    start(extra)
    travel_to extra.expires_at + 1.minute
    notify(extra, data(extra))
    assert_response :success

    get detail_path(extra), headers: headers_for(@buyer, @apps.first)
    assert_response :ok
    assert_equal [ "review", nil, false, false ],
      response.parsed_body.values_at("payment_status", "paid", "counted", "extension_review")
    assert_equal 0, ledger.minutes
  end

  private

  def headers_for(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def list_path(parent = @row, app: @apps.first)
    api_mini_program_appointment_supplements_path(app.appid, parent.order_no)
  end

  def detail_path(extra, parent: @row, app: @apps.first)
    api_mini_program_appointment_supplement_path(app.appid, parent.order_no, extra.order_no)
  end
end
