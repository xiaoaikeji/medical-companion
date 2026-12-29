require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPointBatchesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @other_app = %w[pointsA pointsB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @buyer, @other = %w[甲 乙].map { |name| User.create!(platform: "wechat", nickname: name) }
    @token = issue(@buyer)
    @path = api_mini_program_point_batches_path(@program.appid)
    @ledger = Points::Ledger.new(@buyer)
  end

  test "reads cross-app batches across multi-lot hold and spend, excludes exhausted batches, and isolates accounts" do
    other_app_token = issue(@buyer, @other_app)
    other_user_token = issue(@other, @program)

    grant(200, "ORD-1001", days: 30, app: @program)
    grant(150, "ORD-1002", days: 365, app: @other_app)
    Points::Ledger.new(@other).grant!(key: "ORD-OTHER", app: @program, source: "service",
      number: "ORD-OTHER", amount: 500, days: 365, remark: "他人备注")
    hold = @ledger.hold!(key: "hold-1", number: "order-secret", source: "service", amount: 220, deadline: 1.hour.from_now)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@token)
      assert_response :ok
      assert_includes response.headers["Cache-Control"], "no-store"
      %w[完单 ORD-1001 ORD-1002 order-secret service 他人备注].each { |leaked| refute_includes response.body, leaked }

      body = response.parsed_body
      assert_equal %w[items next_before_id], body.keys.sort
      assert_nil body["next_before_id"]
      assert_equal %w[id kind available held created_at expires_at].sort, body["items"].first.keys.sort
      assert_equal [ [ "grant", 130, 20 ], [ "grant", 0, 200 ] ],
        body["items"].map { |i| i.values_at("kind", "available", "held") }

      get api_mini_program_point_batches_path(@other_app.appid), headers: auth(other_app_token)
      assert_response :ok
      assert_equal body["items"].pluck("id"), response.parsed_body["items"].pluck("id")

      get @path, headers: auth(other_user_token)
      assert_response :ok
      assert_equal [ [ "grant", 500, 0 ] ],
        response.parsed_body["items"].map { |i| i.values_at("kind", "available", "held") }
    end

    @ledger.settle!(key: "pay-1", hold: hold, outcome: :paid, paid_at: Time.current)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@token)
      assert_response :ok
      assert_equal [ [ "grant", 130, 0 ] ],
        response.parsed_body["items"].map { |i| i.values_at("kind", "available", "held") }
    end
  end

  test "excludes expired unheld batches while retaining expired batches that still have active holds" do
    other_token = issue(@other, @program)
    freeze_time
    credit = grant(100, "ORD-EXP-HELD", days: 1, app: @program)
    Points::Ledger.new(@other).grant!(key: "ORD-EXP-FREE", app: @program, source: "service",
      number: "ORD-EXP-FREE", amount: 100, days: 1, remark: "完单")

    @ledger.hold!(key: "hold-exp", number: "order-exp", source: "service", amount: 40, deadline: 1.hour.from_now)
    expires = credit.entries.sole.expires_at
    travel_to expires - 1.second
    get @path, headers: auth(@token)
    assert_response :ok
    assert_equal [ 60, 40 ], response.parsed_body["items"].first.values_at("available", "held")
    travel_to expires
    get @path, headers: auth(@token)
    assert_response :ok
    assert_equal [ [ "grant", 0, 40 ] ],
      response.parsed_body["items"].map { |i| i.values_at("kind", "available", "held") }

    get @path, headers: auth(other_token)
    assert_response :ok
    assert_equal({ "items" => [], "next_before_id" => nil }, response.parsed_body)
  end

  test "checks the whole account even when the cursor selects no rows" do
    grant(30, "ORD-X")
    User.where(id: @buyer.id).update_all(points: 31)
    get @path, params: { before_id: 1 }, headers: auth(@token)
    assert_response :conflict
    assert_equal "points_mismatch", response.parsed_body["code"]
    assert_not response.parsed_body.key?("items")
  end

  test "disabled points have no batch endpoint" do
    prior = Points.policy
    Points.policy = nil
    get @path, headers: auth(@token)
    assert_response :not_found
    assert_empty response.body
  ensure
    Points.policy = prior
  end

  test "paginates backward by before_id and rejects invalid query or GET body" do
    21.times { |i| grant(10 + i, "ORD-B-#{i}") }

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

  test "missing, expired, wrong app, revoked, disabled account and paused application never return batches" do
    grant(100, "ORD-AUTH-1")

    get @path
    assert_response :unauthorized

    get api_mini_program_point_batches_path(@other_app.appid), headers: auth(@token)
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
