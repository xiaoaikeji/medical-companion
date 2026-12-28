require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPointsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @other_app = %w[pointsA pointsB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @buyer, @other = %w[甲 乙].map { |name| User.create!(platform: "wechat", nickname: name) }
    @token = issue(@buyer)
    @path = api_mini_program_points_path(@program.appid)
    @ledger = Points::Ledger.new(@buyer)
  end

  test "returns zero initially, aggregates same user across apps, isolates other accounts, and stays read-only" do
    other_app_token = issue(@buyer, @other_app)
    other_user_token = issue(@other, @program)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@token)
      assert_response :ok
      assert_equal({ "available" => 0 }, response.parsed_body)
    end

    grant(200, "ORD-1001", app: @program)
    grant(150, "ORD-1002", app: @other_app)
    Points::Ledger.new(@other).grant!(key: "ORD-2001", source: "service", number: "ORD-2001",
      amount: 999, days: 365, remark: "完单")

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@token)
      assert_response :ok
      assert_equal({ "available" => 350 }, response.parsed_body)

      get api_mini_program_points_path(@other_app.appid), headers: auth(other_app_token)
      assert_response :ok
      assert_equal({ "available" => 350 }, response.parsed_body)

      get @path, headers: auth(other_user_token)
      assert_response :ok
      assert_equal({ "available" => 999 }, response.parsed_body)
    end
  end

  test "held and expired amounts are unavailable even before expiry cleanup" do
    grant(100, "ORD-EXP-1", days: 1)
    grant(250, "ORD-LONG-1")
    hold(60, "HOLD-1")

    get @path, headers: auth(@token)
    assert_response :ok
    assert_equal({ "available" => 290 }, response.parsed_body)
    travel 2.days do
      get @path, headers: auth(@token)
      assert_response :ok
      assert_equal({ "available" => 250 }, response.parsed_body)
    end
    assert_equal 350, @buyer.reload.points
  end

  test "rejects query parameters and request bodies" do
    get @path, params: { user_id: @other.id }, headers: auth(@token)
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
    assert_not response.parsed_body.key?("available")

    get @path, headers: auth(@token).merge("CONTENT_TYPE" => "application/json"),
      env: { "RAW_POST_DATA" => { user_id: @other.id }.to_json }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
  end

  test "a disabled feature cannot disclose any points" do
    prior = Points.policy
    grant(350, "ORD-OFF-1")
    Points.policy = nil
    get @path, headers: auth(@token)
    assert_response :not_found
    assert_empty response.body
  ensure
    Points.policy = prior
  end

  test "an actual account mismatch never returns a false zero or raw ledger details" do
    @buyer.update_column(:points, 999)
    get @path, headers: auth(@token)
    assert_response :conflict
    assert_equal "points_mismatch", response.parsed_body["code"]
    assert_not response.parsed_body.key?("available")
    refute_includes response.body, "##{@buyer.id}"
    refute_includes response.body, "999"
    assert_equal 999, @buyer.reload.points
  end

  test "missing, expired, wrong app, revoked, disabled account and paused application never return points" do
    grant(350, "ORD-AUTH-1")

    get @path
    assert_response :unauthorized

    get api_mini_program_points_path(@other_app.appid), headers: auth(@token)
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

  def hold(amount, key)
    @ledger.hold!(key: key, source: "service", number: key, amount: amount, deadline: 10.minutes.from_now)
  end
end
