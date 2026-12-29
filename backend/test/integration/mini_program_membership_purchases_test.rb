require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramMembershipPurchasesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @other_app = %w[memberA memberB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @buyer, @other = %w[甲 乙].map { |name| User.create!(platform: "wechat", nickname: name) }
    @token = issue(@buyer)
    @path = api_mini_program_membership_purchases_path(@program.appid)
    @seq = 0
  end

  test "reads own purchases across apps, excludes app-less and other users, projects fields, and prioritizes reconcile" do
    other_app_token = issue(@buyer, @other_app)
    other_user_token = issue(@other, @program)

    unconfirmed = purchase(state: "created", cents: 3900,
      data: { title: "银卡", price: 3900, credit: 0, secret: "private" },
      payment: { prepay_id: "private_pay" }, paid: nil)
    zero_due = purchase(app: @other_app, state: "active", cents: 0,
      data: { title: "金卡", price: 5900, credit: 5900 }, paid: 0)
    reconciling = purchase(state: "closed", cents: 3900,
      data: { title: "核账卡", price: 3900, credit: 0 },
      payment: { issue: "private_issue" }, paid: 3900, refunded: 1000, refund_status: "partial")
    purchase(app: nil, state: "active", cents: 3900, paid: 3900)
    other_row = purchase(user: @other, state: "active", cents: 3900, paid: 3900)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@token)
      assert_response :ok
      assert_includes response.headers["Cache-Control"], "no-store"
      refute_includes response.body, "private"
      refute_includes response.body, "issue"
      refute_includes response.body, "prepay_id"

      body = response.parsed_body
      assert_equal %w[items next_before_id], body.keys.sort
      assert_nil body["next_before_id"]
      assert_equal [ reconciling.id, zero_due.id, unconfirmed.id ], body["items"].pluck("id")

      assert_equal({
        "id" => unconfirmed.id,
        "number" => unconfirmed.number,
        "title" => "银卡",
        "state" => "created",
        "price" => 3900,
        "credit" => 0,
        "due" => 3900,
        "paid" => nil,
        "refunded" => 0,
        "refund_status" => "none",
        "created_at" => unconfirmed.created_at.utc.iso8601(3)
      }, body["items"].last)
      assert_equal [ 0, 0, "active" ], body["items"][1].values_at("due", "paid", "state")
      assert_equal [ "reconcile", 3900, 1000, "partial" ],
        body["items"].first.values_at("state", "paid", "refunded", "refund_status")

      get api_mini_program_membership_purchases_path(@other_app.appid), headers: auth(other_app_token)
      assert_response :ok
      assert_equal body["items"].pluck("id"), response.parsed_body["items"].pluck("id")

      get @path, headers: auth(other_user_token)
      assert_response :ok
      assert_equal [ other_row.id ], response.parsed_body["items"].pluck("id")
    end
  end

  test "paginates backward by before_id with max 20 items and null cursor on final or empty page" do
    created = 21.times.map { purchase(state: "active", cents: 3900, paid: 3900) }

    get @path, headers: auth(@token)
    assert_response :ok
    page1 = response.parsed_body
    assert_equal 20, page1["items"].size
    assert_equal page1["items"].last["id"], page1["next_before_id"]

    purchase
    get @path, params: { before_id: page1["next_before_id"].to_s }, headers: auth(@token)
    assert_response :ok
    page2 = response.parsed_body
    assert_equal 1, page2["items"].size
    assert_nil page2["next_before_id"]
    assert_equal created.map(&:id).reverse, page1["items"].pluck("id") + page2["items"].pluck("id")

    get @path, params: { before_id: page2["items"].last["id"].to_s }, headers: auth(@token)
    assert_response :ok
    assert_equal({ "items" => [], "next_before_id" => nil }, response.parsed_body)
  end

  test "rejects invalid query parameters and GET request body with 400 invalid_query" do
    row = purchase

    [
      { user_id: @other.id },
      { before_id: row.id.to_s, extra: "1" },
      { before_id: "" },
      { before_id: "0" },
      { before_id: "01" },
      { before_id: "-1" },
      { before_id: "abc" },
      { before_id: "9007199254740992" }
    ].each do |params|
      get @path, params: params, headers: auth(@token)
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
    end

    get @path, headers: auth(@token), env: { "RAW_POST_DATA" => '{"user_id":1}' }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
  end

  test "returns 409 membership_purchase_unavailable when required purchase data is invalid without leaking secrets" do
    purchase(cents: 3900, data: { price: 3900, credit: 0, internal_note: "private" })
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@token)
      assert_response :conflict
      assert_equal "membership_purchase_unavailable", response.parsed_body["code"]
      assert_not response.parsed_body.key?("items")
      refute_includes response.body, "private"
    end

    other_token = issue(@other, @program)
    purchase(user: @other, cents: 3900, data: { title: "银卡", price: 3900, credit: 100 })
    get @path, headers: auth(other_token)
    assert_response :conflict
    assert_equal "membership_purchase_unavailable", response.parsed_body["code"]
  end

  test "missing, expired, wrong app, revoked, disabled account and paused application never return purchases" do
    purchase

    get @path
    assert_response :unauthorized

    get api_mini_program_membership_purchases_path(@other_app.appid), headers: auth(@token)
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

  test "unconfirmed payment, zero and contradictory refund amounts never look like a successful refund" do
    [
      { paid: nil, refund_status: "full" },
      { paid: 0 },
      { paid: 2900 },
      { paid: 3900, refunded: 1000, refund_status: "full" },
      { paid: 3900, refunded: 3900, refund_status: "partial" },
      { paid: 3900, refunded: 1000, refund_status: "none" }
    ].each do |values|
      MembershipRecord.transaction(requires_new: true) do
        purchase(**values)
        get @path, headers: auth(@token)
        assert_response :conflict
        assert_equal "membership_purchase_unavailable", response.parsed_body["code"]
        raise ActiveRecord::Rollback
      end
    end
  end

  test "membership history is unavailable when the business policy is disabled" do
    prior = Memberships.policy
    purchase
    Memberships.policy = nil
    get @path, headers: auth(@token)
    assert_response :not_found
    assert_empty response.body
  ensure
    Memberships.policy = prior
  end

  private

  def issue(user, app = @program)
    identity = UserApp.create!(app: app, user: user, openid: "test-#{app.appid}-#{user.id}")
    MiniProgramSession.issue!(identity).fetch(:token)
  end

  def auth(token)
    { "Authorization" => "Bearer #{token}" }
  end

  def purchase(user: @buyer, app: @program, state: "created", cents: 3900,
    data: { title: "银卡", price: 3900, credit: 0 }, payment: {}, paid: nil, **extra)
    @seq += 1
    MembershipRecord.create!(user: user, app: app, number: format("261228%06d", @seq), kind: "purchase",
      state: state, cents: cents, data: data, payment: payment, paid: paid, **extra)
  end
end
