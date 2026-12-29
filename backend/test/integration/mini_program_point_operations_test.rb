require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPointOperationsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @other_app = %w[pointsA pointsB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @buyer, @other = %w[甲 乙].map { |name| User.create!(platform: "wechat", nickname: name) }
    @token = issue(@buyer)
    @path = api_mini_program_point_operations_path(@program.appid)
    @ledger = Points::Ledger.new(@buyer)
  end

  test "reads cross-app operations once per multi-lot spend, isolates accounts, and leaks no private fields" do
    other_app_token = issue(@buyer, @other_app)
    other_user_token = issue(@other, @program)

    grant(200, "ORD-1001", app: @program)
    grant(150, "ORD-1002", app: @other_app)
    hold = @ledger.hold!(key: "hold-1", number: "order-secret", source: "service", amount: 220, deadline: 1.hour.from_now)
    @ledger.settle!(key: "pay-1", hold: hold, outcome: :paid, paid_at: Time.current)
    Points::Ledger.new(@other).grant!(key: "ORD-OTHER", app: @program, source: "service",
      number: "ORD-OTHER", amount: 500, days: 365, remark: "他人备注")

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@token)
      assert_response :ok
      assert_includes response.headers["Cache-Control"], "no-store"
      %w[完单 ORD-1001 ORD-1002 order-secret service 他人备注 discarded available].each do |leaked|
        refute_includes response.body, leaked
      end

      body = response.parsed_body
      assert_equal %w[items next_before_id], body.keys.sort
      assert_nil body["next_before_id"]
      assert_equal 4, body["items"].size
      assert_equal %w[id kind amount balance_delta held_delta created_at].sort, body["items"].first.keys.sort
      assert_equal [
        [ "spend", 220, -220, -220 ],
        [ "hold", 220, 0, 220 ],
        [ "grant", 150, 150, 0 ],
        [ "grant", 200, 200, 0 ]
      ], body["items"].map { |i| i.values_at("kind", "amount", "balance_delta", "held_delta") }

      get api_mini_program_point_operations_path(@other_app.appid), headers: auth(other_app_token)
      assert_response :ok
      assert_equal body["items"].pluck("id"), response.parsed_body["items"].pluck("id")

      get @path, headers: auth(other_user_token)
      assert_response :ok
      assert_equal [ [ "grant", 500, 500, 0 ] ],
        response.parsed_body["items"].map { |i| i.values_at("kind", "amount", "balance_delta", "held_delta") }
    end
  end

  test "paginates backward by before_id and rejects invalid query or GET body" do
    21.times { |i| grant(10 + i, "ORD-P-#{i}") }

    get @path, headers: auth(@token)
    assert_response :ok
    page1 = response.parsed_body
    assert_equal 20, page1["items"].size
    assert_equal page1["items"].last["id"], page1["next_before_id"]

    get @path, params: { before_id: page1["next_before_id"].to_s }, headers: auth(@token)
    assert_response :ok
    page2 = response.parsed_body
    assert_equal 1, page2["items"].size
    assert_nil page2["next_before_id"]

    get @path, params: { before_id: page2["items"].last["id"].to_s }, headers: auth(@token)
    assert_response :ok
    assert_equal({ "items" => [], "next_before_id" => nil }, response.parsed_body)

    get @path, params: { user_id: @other.id }, headers: auth(@token)
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    get @path, headers: auth(@token), env: { "RAW_POST_DATA" => '{"user_id":1}' }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
  end

  test "returns 409 points_mismatch when operation entries do not match expected delta" do
    other_token = issue(@other, @program)
    grant = Points::Ledger.new(@other).grant!(key: "bad-grant", source: "service", number: "ORD-BAD-RET",
      amount: 100, remark: "完单")
    PointOperation.where(id: grant.id).update_all(amount: 101)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(other_token)
      assert_response :conflict
      assert_equal "points_mismatch", response.parsed_body["code"]
      assert_not response.parsed_body.key?("items")
      refute_includes response.body, "ORD-BAD-RET"
    end
  end

  test "unfreezing and a partially expired return reflect the actual points credited" do
    freeze_time do
      grant(100, "batch1", days: 1)
      grant(200, "batch2", days: 0)
      hold = @ledger.hold!(key: "first", source: "service", number: "one", amount: 140, deadline: 1.hour.from_now)
      spend = @ledger.settle!(key: "pay", hold: hold, outcome: :paid, paid_at: Time.current)
      assert_equal 2, spend.entries.size
      travel 2.days
      @ledger.return!(key: "refund1", spend: spend, number: "R1", amount: 70, responsibility: :user, remark: "退分")
      travel 8.days
      @ledger.return!(key: "refund2", spend: spend, number: "R2", amount: 50, responsibility: :user, remark: "退分")
      hold = @ledger.hold!(key: "second", source: "service", number: "two", amount: 10, deadline: 1.hour.from_now)
      @ledger.settle!(key: "close", hold: hold, outcome: :closed)
      get @path, headers: auth(@token)
      assert_response :ok
      assert_equal [
        [ "release", 10, 0, -10 ], [ "hold", 10, 0, 10 ],
        [ "return", 50, 20, 0 ], [ "expire", 70, -70, 0 ], [ "return", 70, 70, 0 ]
      ], response.parsed_body["items"].first(5).map { |item| item.values_at("kind", "amount", "balance_delta", "held_delta") }
    end
  end

  test "missing, expired, wrong app, revoked, disabled account and paused application never return operations" do
    grant(100, "ORD-AUTH-1")

    get @path
    assert_response :unauthorized

    get api_mini_program_point_operations_path(@other_app.appid), headers: auth(@token)
    assert_response :unauthorized

    travel 31.days do
      get @path, headers: auth(@token)
      assert_response :unauthorized
      assert_equal "session_expired", response.parsed_body["code"]
    end

    MiniProgramSession.new(@program, @token).revoke!
    get @path, headers: auth(@token)
    assert_response :unauthorized

    @token = MiniProgramSession.issue!(UserApp.for_app(@program).find_by!(user: @buyer)).fetch(:token)
    @buyer.update!(status: "disabled")
    get @path, headers: auth(@token)
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]

    @program.update!(status: "disabled")
    get @path, headers: auth(@token)
    assert_response :forbidden
    assert_equal "disabled", response.parsed_body["status"]
  end

  private

  def issue(user, app = @program)
    identity = UserApp.create!(app: app, user: user, openid: "test-#{app.appid}-#{user.id}")
    MiniProgramSession.issue!(identity).fetch(:token)
  end

  def auth(token)
    { "Authorization" => "Bearer #{token}" }
  end

  def grant(amount, number, days: 365, app: nil)
    @ledger.grant!(key: number, app: app, source: "service", number: number, amount: amount, days: days, remark: "完单")
  end
end
