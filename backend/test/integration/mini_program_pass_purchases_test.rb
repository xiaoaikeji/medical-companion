require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPassPurchasesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @other_app = %w[passBuyA passBuyB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @buyer, @recipient = %w[购卡人 受赠人].map { |name| User.create!(platform: "wechat", nickname: name) }
    @buyer_token = issue(@buyer)
    @recipient_token = issue(@recipient)
    @path = api_mini_program_pass_purchases_path(@program.appid)
  end

  test "reads own purchases across apps, hides gifted purchase from recipient, excludes app-less rows, and handles reconcile" do
    buyer_other_app_token = issue(@buyer, @other_app)

    reserved = build_purchase(number: "RUN_2026.12-a1", state: "reserved", paid: nil, paid_at: nil,
      snapshot: { name: "门诊卡", due: 30000, secret: "private" }, payment: { prepay_id: "private_pay" })
    paid = build_purchase(app: @other_app, state: "paid", paid: 30000,
      snapshot: { name: "门诊卡", due: 30000, groups: { "clinic" => { "title" => "陪诊", "units" => 3 } } })
    PassCard.create!(pass_purchase: paid, holder: @recipient, activate_by: 30.days.from_now)
    zero_retired = build_purchase(state: "retired", paid: 0, snapshot: { name: "零元卡", due: 0 })
    refunded = build_purchase(state: "refunded", paid: 30000, refunded: 30000, refund_status: "full")
    closed_reconcile = build_purchase(state: "closed", paid: nil, paid_at: nil,
      snapshot: { name: "关单迟到卡", due: 30000 }, payment: { issue: "private_issue" })
    mismatch_reconcile = build_purchase(state: "reserved", paid: nil, paid_at: nil,
      snapshot: { name: "金额待核卡", due: 30000 }, payment: { issue: "cash", paid_cents: 29900 })
    build_purchase(app: nil, state: "paid", paid: 30000)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@recipient_token)
      assert_response :ok
      assert_equal({ "items" => [], "next_before_id" => nil }, response.parsed_body)

      get @path, headers: auth(@buyer_token)
      assert_response :ok
      assert_includes response.headers["Cache-Control"], "no-store"
      refute_includes response.body, "private"
      refute_includes response.body, "issue"
      refute_includes response.body, "prepay_id"
      refute_includes response.body, "groups"

      body = response.parsed_body
      assert_equal %w[items next_before_id], body.keys.sort
      assert_nil body["next_before_id"]
      assert_equal [ mismatch_reconcile.id, closed_reconcile.id, refunded.id, zero_retired.id, paid.id, reserved.id ],
        body["items"].pluck("id")

      assert_equal({
        "id" => reserved.id,
        "number" => "RUN_2026.12-a1",
        "name" => "门诊卡",
        "state" => "reserved",
        "due" => 30000,
        "paid" => nil,
        "refunded" => 0,
        "refund_status" => "none",
        "created_at" => reserved.created_at.utc.iso8601(3)
      }, body["items"].last)
      assert_equal [ "retired", 0, 0, "none" ], body["items"][3].values_at("state", "due", "paid", "refund_status")
      assert_equal [ "refunded", 30000, "full" ], body["items"][2].values_at("state", "refunded", "refund_status")
      assert_equal [ "reconcile", nil ], body["items"][1].values_at("state", "paid")
      assert_equal [ "reconcile", 30000, nil ], body["items"][0].values_at("state", "due", "paid")

      get api_mini_program_pass_purchases_path(@other_app.appid), headers: auth(buyer_other_app_token)
      assert_response :ok
      assert_equal body["items"].pluck("id"), response.parsed_body["items"].pluck("id")
    end
  end

  test "paginates backward by before_id and rejects invalid query or GET body" do
    rows = 21.times.map { build_purchase }

    get @path, headers: auth(@buyer_token)
    assert_response :ok
    page1 = response.parsed_body
    assert_equal 20, page1["items"].size
    assert_equal page1["items"].last["id"], page1["next_before_id"]

    get @path, params: { before_id: page1["next_before_id"].to_s }, headers: auth(@buyer_token)
    assert_response :ok
    page2 = response.parsed_body
    assert_equal 1, page2["items"].size
    assert_nil page2["next_before_id"]
    assert_equal rows.map(&:id).reverse, page1["items"].pluck("id") + page2["items"].pluck("id")

    get @path, params: { user_id: @recipient.id }, headers: auth(@buyer_token)
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    get @path, headers: auth(@buyer_token), env: { "RAW_POST_DATA" => '{"user_id":1}' }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
  end

  test "returns 409 pass_purchase_unavailable on dirty data without leaking details" do
    build_purchase(snapshot: { due: 30000, secret: "private" })
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@buyer_token)
      assert_response :conflict
      assert_equal "pass_purchase_unavailable", response.parsed_body["code"]
      assert_not response.parsed_body.key?("items")
      refute_includes response.body, "private"
    end

    build_purchase(user: @recipient, state: "paid", paid: 20000, payment: { issue: "invalid" }, snapshot: { name: "门诊卡", due: 30000 })
    get @path, headers: auth(@recipient_token)
    assert_response :conflict
    assert_equal "pass_purchase_unavailable", response.parsed_body["code"]
  end

  test "missing, expired, wrong app, revoked, disabled account and paused application never return purchases" do
    build_purchase

    get @path
    assert_response :unauthorized

    get api_mini_program_pass_purchases_path(@other_app.appid), headers: auth(@buyer_token)
    assert_response :unauthorized

    travel 31.days do
      get @path, headers: auth(@buyer_token)
      assert_response :unauthorized
      assert_equal "session_expired", response.parsed_body["code"]
    end

    MiniProgramSession.new(@program, @buyer_token).revoke!
    get @path, headers: auth(@buyer_token)
    assert_response :unauthorized

    @buyer_token = MiniProgramSession.issue!(UserApp.for_app(@program).find_by!(user: @buyer)).fetch(:token)
    @buyer.update!(status: "disabled")
    get @path, headers: auth(@buyer_token)
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]

    @program.update!(status: "disabled")
    get @path, headers: auth(@buyer_token)
    assert_response :forbidden
    assert_equal "disabled", response.parsed_body["status"]
  end

  test "overdue attempted checkout needs reconciliation unless it was refused" do
    data = { name: "购卡", due: 100, payment_deadline: 1.minute.ago.iso8601 }
    [ {}, { prepay_attempted: true }, { prepay_attempted: true, prepay_outcome: "rejected" } ].each do |payment|
      build_purchase(state: "reserved", paid: nil, paid_at: nil, snapshot: data, payment: payment)
    end
    get @path, headers: auth(@buyer_token)
    assert_response :ok
    assert_equal %w[reserved reconcile reserved], response.parsed_body["items"].pluck("state")
  end

  test "standalone refunds count only confirmed shares, never double count a receipt" do
    sale = build_purchase(state: "refunded")
    receipt = build_purchase(state: "refunded", refunded: 30000, refund_status: "full", payment_no: "sample")
    partial = build_purchase
    [ sale, receipt, partial ].each do |row|
      card = row.create_pass_card!(holder: @recipient)
      %w[confirmed held failed].each do |state|
        next if row != partial && state == "held"
        card.pass_entries.create!(user: @buyer, number: BusinessNumber.generate, kind: "refund", bucket: "clinic",
          units: 1, cents: row == partial ? 10000 : 30000, state: state)
      end
    end
    get @path, headers: auth(@buyer_token)
    assert_response :ok
    items = response.parsed_body["items"]
    assert_equal %w[processing full full], items.pluck("refund_status")
    assert_equal [ 10000, 30000, 30000 ], items.pluck("refunded")
    assert_equal 0, sale.reload.refunded
  end

  private

  def issue(user, app = @program)
    identity = UserApp.create!(app: app, user: user, openid: "test-#{app.appid}-#{user.id}")
    MiniProgramSession.issue!(identity).fetch(:token)
  end

  def auth(token)
    { "Authorization" => "Bearer #{token}" }
  end

  def build_purchase(user: @buyer, app: @program, number: BusinessNumber.generate, state: "paid",
    paid: 30000, paid_at: Time.current, snapshot: { name: "门诊卡", due: 30000 }, payment: {}, **extra)
    offer = MarketingOffer.create!(name: "门诊卡", kind: "plan", enabled: true, terms: {})
    PassPurchase.create!(user: user, app: app, marketing_offer: offer, number: number,
      state: state, paid: paid, paid_at: paid_at, snapshot: snapshot, payment: payment, **extra)
  end
end
