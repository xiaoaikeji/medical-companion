require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class MiniProgramAppointmentsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentSetup
  include AppointmentBenefits

  setup do
    prepare_appointments
    @path = api_mini_program_appointments_path(@apps.first.appid)
    @order = record
    @primary = auth
    @secondary = auth(@buyer, @apps.last)
    @foreign_token = auth(@other)
  end

  test "reads own list and detail across apps, isolates other users, and leaks no medical or contact info" do
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: @primary
      assert_response :ok
      assert_includes response.headers["Cache-Control"], "no-store"
      %w[patient phone hospital address user_id app_id lock_version order_no payment_no].each do |leaked|
        refute_includes response.body, leaked
      end

      body = response.parsed_body
      assert_equal %w[items next_before_id], body.keys.sort
      assert_nil body["next_before_id"]
      assert_equal [ {
        "id" => @order.id,
        "number" => @order.order_no,
        "service_name" => @order.item.fetch("name"),
        "status" => @order.status,
        "payment_status" => @order.payment_label_key,
        "refund_status" => @order.refund_status,
        "amount_due" => 18800,
        "scheduled_at" => @at.utc.iso8601(3),
        "created_at" => @order.created_at.utc.iso8601(3)
      } ], body["items"]

      get detail_path(@order), headers: @primary
      assert_response :ok
      assert_includes response.headers["Cache-Control"], "no-store"
      %w[patient phone hospital address user_id app_id lock_version order_no payment_no].each do |leaked|
        refute_includes response.body, leaked
      end
      assert_equal body["items"].first.merge(
        "version" => @order.lock_version,
        "paid" => 0,
        "refunded" => 0,
        "payment_started" => false,
        "completed_at" => nil,
        "payment_expires_at" => @order.expires_at.utc.iso8601(3)
      ), response.parsed_body.except("server_time")
      assert_match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z\z/, response.parsed_body["server_time"])

      get api_mini_program_appointments_path(@apps.last.appid), headers: @secondary
      assert_response :ok
      assert_equal [ @order.id ], response.parsed_body["items"].pluck("id")

      get api_mini_program_appointment_path(@apps.last.appid, @order.order_no), headers: @secondary
      assert_response :ok
      assert_equal @order.order_no, response.parsed_body["number"]

      get @path, headers: @foreign_token
      assert_response :ok
      assert_equal({ "items" => [], "next_before_id" => nil }, response.parsed_body)

      get detail_path(@order), headers: @foreign_token
      assert_response :not_found

      get api_mini_program_appointment_path(@apps.first.appid, "000000000000"), headers: @primary
      assert_response :not_found
    end
  end

  test "reading again keeps the original payment deadline and only moves the server clock" do
    original = @order.expires_at.utc.iso8601(3)
    get detail_path(@order), headers: @primary
    first = response.parsed_body
    travel 1.minute do
      get detail_path(@order), headers: @primary
      assert_response :ok
    end
    assert_equal [ original, original ], [ first["payment_expires_at"], response.parsed_body["payment_expires_at"] ]
    assert_operator response.parsed_body["server_time"], :>, first["server_time"]
  end

  test "profile shortcuts scope each status to the buyer before pagination" do
    record(@b, "coordinating", at: @at + 3.hours, accept_coordination: true)
    assert_equal "pending_payment", @order.status
    path = "#{@path}/status/pending_payment"
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get path, headers: @primary
      assert_response :ok
      assert_equal [ @order.id ], response.parsed_body["items"].pluck("id")
      get path, params: { before_id: @order.id }, headers: @primary
      assert_response :ok
      assert_empty response.parsed_body["items"]
      get path, headers: @foreign_token
      assert_response :ok
      assert_empty response.parsed_body["items"]
      %w[scheduled in_service completed].each do |status|
        get "#{@path}/status/#{status}", headers: @primary
        assert_response :ok
        assert_empty response.parsed_body["items"]
      end
      get path, headers: @primary, params: { user_id: @other.id }
      assert_response :bad_request
      get path, headers: @primary, params: { status: "completed" }
      assert_response :bad_request
    end
    get "#{@path}/status/unknown", headers: @primary
    assert_response :not_found
  end

  test "preserves zero vs null amounts, payment review hiding paid, cursor pagination, and query/body rejection" do
    intake = Appointments::Intake.new(@b)
    input = { key: "card", values: @values.merge(at: @at + 1.hour) }
    quote = intake.preview(**input, choice: "card", card_id: pass_card.id, bucket: "office")
    zero_order = intake.record!(**input, ticket: quote.ticket)
    waiting = record(@b, "waiting", at: @at + 3.hours, accept_coordination: true)

    get detail_path(zero_order), headers: @primary
    assert_response :ok
    assert_equal [ 0, 0, "settling" ], response.parsed_body.values_at("amount_due", "paid", "payment_status")
    assert_same false, response.parsed_body["payment_started"]
    assert_nil response.parsed_body["payment_expires_at"]

    get detail_path(waiting), headers: @primary
    assert_response :ok
    assert_nil response.parsed_body["amount_due"]

    Order.where(id: @order.id).update_all(payment: { "issue" => "conflict" })
    get detail_path(@order), headers: @primary
    assert_response :ok
    assert_equal [ "review", nil ], response.parsed_body.values_at("payment_status", "paid")
    refute_includes response.body, "conflict"

    get @path, params: { before_id: waiting.id.to_s }, headers: @primary
    assert_response :ok
    assert_equal [ zero_order.id, @order.id ], response.parsed_body["items"].pluck("id")

    get @path, params: { user_id: @other.id }, headers: @primary
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    get detail_path(@order), params: { user_id: @other.id }, headers: @primary
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    get detail_path(@order), headers: @primary, env: { "RAW_POST_DATA" => '{"user_id":1}' }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
  end

  test "detail exposes strictly boolean payment_started without leaking payment_no or credentials" do
    assert @order.checkout.present? && @order.expires_at.future? && @order.payable.positive?
    get detail_path(@order), headers: @primary
    assert_response :ok
    assert_same false, response.parsed_body["payment_started"]
    refute_includes response.body, "payment_no"

    payment_no = "20261231000000000001"
    config_ref = "0123456789abcdef" * 4
    Order.where(id: @order.id).update_all(
      payment_no: payment_no,
      payment: {
        "channel" => "wechat",
        "version" => "v3",
        "mch_id" => "1900000001",
        "config_ref" => config_ref,
        "appid" => "wx0000000000000001",
        "payer_id" => "openid_synthetic_0001"
      }
    )
    leaked_tokens = [ "payment_no", payment_no, "mch_id", "1900000001", "config_ref", config_ref, "wx0000000000000001", "payer_id", "openid_synthetic_0001" ]

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: @primary
      assert_response :ok
      assert_not response.parsed_body["items"].first.key?("payment_started")
      leaked_tokens.each { |token| refute_includes response.body, token }

      get detail_path(@order), headers: @primary
      assert_response :ok
      assert_same true, response.parsed_body["payment_started"]
      assert_equal "unpaid", response.parsed_body["payment_status"]
      leaked_tokens.each { |token| refute_includes response.body, token }

      get detail_path(@order), headers: @foreign_token
      assert_response :not_found
    end
  end

  test "returns 409 appointment_mismatch on corrupted snapshot without leaking details" do
    Order.where(id: @order.id).update_all(snapshot: @order.snapshot.merge("item" => { "secret" => "private" }))

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: @primary
      assert_response :conflict
      assert_equal "appointment_mismatch", response.parsed_body["code"]
      assert_not response.parsed_body.key?("items")
      refute_includes response.body, "private"

      get detail_path(@order), headers: @primary
      assert_response :conflict
      assert_equal "appointment_mismatch", response.parsed_body["code"]
      refute_includes response.body, "private"
    end
  end

  test "missing, expired, wrong app, revoked, disabled account and paused application never return orders" do
    token = auth(@buyer, @apps.first)

    get @path
    assert_response :unauthorized
    get detail_path(@order)
    assert_response :unauthorized

    get @path, headers: auth(@buyer, @apps.last)
    assert_response :unauthorized

    travel 31.days do
      get detail_path(@order), headers: token
      assert_response :unauthorized
      assert_equal "session_expired", response.parsed_body["code"]
    end

    raw_token = token["Authorization"].delete_prefix("Bearer ")
    MiniProgramSession.new(@apps.first, raw_token).revoke!
    get @path, headers: token
    assert_response :unauthorized

    fresh = auth(@buyer, @apps.first)
    @buyer.update!(status: "disabled")
    get detail_path(@order), headers: fresh
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]

    @apps.first.update!(status: "disabled")
    get @path, headers: fresh
    assert_response :forbidden
    assert_equal "disabled", response.parsed_body["status"]
  end

  private

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def detail_path(order = @order)
    api_mini_program_appointment_path(@apps.first.appid, order.order_no)
  end
end
