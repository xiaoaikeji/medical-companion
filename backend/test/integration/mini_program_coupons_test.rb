require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramCouponsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  ISO_UTC_MS = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z\z/

  setup do
    @program, @other_app = %w[couponsA couponsB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @buyer, @other = %w[甲 乙].map { |name| User.create!(platform: "wechat", nickname: name) }
    @token = issue(@buyer)
    @path = api_mini_program_coupons_path(@program.appid)
  end

  test "aggregates same user across apps, isolates accounts, uses issuance snapshot, and stays read-only" do
    other_app_token = issue(@buyer, @other_app)
    other_user_token = issue(@other, @program)

    offer = MarketingOffer.create!(name: "陪诊关怀券", kind: "coupon", enabled: true, terms: {})
    first = Coupon.create!(user: @buyer, app: @program, marketing_offer: offer, state: "available", source: "claim",
      starts_at: 1.day.ago, expires_at: 2.days.from_now,
      snapshot: { name: offer.name, scope: "all", minimum: 0, discount: 2000, points: true, internal_secret: "private" })
    second = Coupon.create!(user: @buyer, app: @other_app, marketing_offer: offer, state: "available", source: "claim",
      starts_at: 1.day.ago, expires_at: 3.days.from_now,
      snapshot: { name: "跨端券", scope: "plans", minimum: 5000, discount: 1000, points: false })
    other_coupon = voucher(user: @other, name: "他人券", discount: 3000)

    offer.update!(name: "已改活动名", enabled: false)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@token)
      assert_response :ok
      assert_includes response.headers["Cache-Control"], "no-store"
      refute_includes response.body, "private"
      refute_includes response.body, "已改活动名"

      body = response.parsed_body
      assert_equal %w[items next_before_id], body.keys.sort
      assert_nil body["next_before_id"]
      assert_equal [ second.id, first.id ], body["items"].pluck("id")
      assert_equal({
        "id" => first.id,
        "name" => "陪诊关怀券",
        "minimum" => 0,
        "discount" => 2000,
        "scope" => "all",
        "points" => true,
        "status" => "available",
        "starts_at" => first.starts_at.utc.iso8601(3),
        "expires_at" => first.expires_at.utc.iso8601(3)
      }, body["items"].last)

      get api_mini_program_coupons_path(@other_app.appid), headers: auth(other_app_token)
      assert_response :ok
      assert_equal body["items"].pluck("id"), response.parsed_body["items"].pluck("id")

      get @path, headers: auth(other_user_token)
      assert_response :ok
      assert_equal [ other_coupon.id ], response.parsed_body["items"].pluck("id")
    end
  end

  test "paginates backward by before_id with max 20 items and null cursor on final or empty page" do
    created = 22.times.map { |i| voucher(name: "券#{i + 1}", discount: 1000 + i) }

    get @path, headers: auth(@token)
    assert_response :ok
    page1 = response.parsed_body
    assert_equal 20, page1["items"].size
    assert_equal page1["items"].last["id"], page1["next_before_id"]

    voucher(name: "翻页期间新领")
    get @path, params: { before_id: page1["next_before_id"].to_s }, headers: auth(@token)
    assert_response :ok
    page2 = response.parsed_body
    assert_equal 2, page2["items"].size
    assert_nil page2["next_before_id"]
    assert_equal created.map(&:id).reverse, page1["items"].pluck("id") + page2["items"].pluck("id")

    get @path, params: { before_id: page2["items"].last["id"].to_s }, headers: auth(@token)
    assert_response :ok
    assert_equal({ "items" => [], "next_before_id" => nil }, response.parsed_body)
  end

  test "computes status from a single current timestamp without mutating state" do
    avail = voucher(name: "可用", starts_at: 1.day.ago, expires_at: 2.days.from_now)
    future = voucher(name: "未生效", starts_at: 1.day.from_now, expires_at: 2.days.from_now)
    expiring = voucher(name: "将过期", starts_at: 1.day.ago, expires_at: 1.hour.from_now)
    held = voucher(name: "占用中", state: "held")
    used = voucher(name: "已核销", state: "used")
    replaced = voucher(name: "已替换", state: "replaced")

    travel 2.hours do
      assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
        get @path, headers: auth(@token)
        assert_response :ok
      end
      by_id = response.parsed_body["items"].index_by { |item| item["id"] }
      assert_equal "available", by_id.fetch(avail.id)["status"]
      assert_equal "future", by_id.fetch(future.id)["status"]
      assert_equal "expired", by_id.fetch(expiring.id)["status"]
      assert_equal "held", by_id.fetch(held.id)["status"]
      assert_equal "used", by_id.fetch(used.id)["status"]
      assert_equal "replaced", by_id.fetch(replaced.id)["status"]
      by_id.each_value do |item|
        assert_match ISO_UTC_MS, item["starts_at"]
        assert_match ISO_UTC_MS, item["expires_at"]
      end
      assert_equal "available", expiring.reload.state
    end
  end

  test "rejects invalid query or body with 400" do
    row = voucher(name: "开关测试券")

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

    get @path, headers: auth(@token).merge("CONTENT_TYPE" => "application/json"),
      env: { "RAW_POST_DATA" => { before_id: row.id }.to_json }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    get @path, headers: auth(@token).merge("CONTENT_TYPE" => "text/plain"), env: { "RAW_POST_DATA" => " " }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
  end

  test "does not expose coupons when the feature is disabled" do
    prior = Marketing.coupons
    voucher(name: "开关测试券")
    Marketing.coupons = nil
    get @path, headers: auth(@token)
    assert_response :not_found
    assert_empty response.body
  ensure
    Marketing.coupons = prior
  end

  test "rejects incomplete or invalid snapshots without leaking details" do
    row = voucher(name: "正常券")
    valid_snapshot = row.snapshot

    [
      valid_snapshot.except("scope").merge("secret" => "internal-detail"),
      valid_snapshot.except("points"),
      valid_snapshot.merge("minimum" => -1),
      valid_snapshot.merge("discount" => 0)
    ].each do |bad_snapshot|
      Coupon.transaction(requires_new: true) do
        Coupon.create!(user: @buyer, app: @program, marketing_offer: row.marketing_offer, state: "available",
          source: "claim", starts_at: 1.day.ago, expires_at: 2.days.from_now, snapshot: bad_snapshot)
        get @path, headers: auth(@token)
        assert_response :conflict
        assert_equal "coupon_unavailable", response.parsed_body["code"]
        assert_not response.parsed_body.key?("items")
        refute_includes response.body, "internal-detail"
        raise ActiveRecord::Rollback
      end
    end
  end

  test "missing, expired, wrong app, revoked, disabled account and paused application never return coupons" do
    voucher(name: "不应返回")

    get @path
    assert_response :unauthorized

    get api_mini_program_coupons_path(@other_app.appid), headers: auth(@token)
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

  def voucher(user: @buyer, app: @program, name: "陪诊关怀券", scope: "all", minimum: 0, discount: 2000,
    stack: true, state: "available", starts_at: 1.day.ago, expires_at: 2.days.from_now)
    offer = MarketingOffer.create!(name: name, kind: "coupon", enabled: true, terms: {})
    Coupon.create!(user: user, app: app, marketing_offer: offer, state: state, source: "claim",
      starts_at: starts_at, expires_at: expires_at,
      snapshot: { name: name, scope: scope, minimum: minimum, discount: discount, points: stack })
  end
end
