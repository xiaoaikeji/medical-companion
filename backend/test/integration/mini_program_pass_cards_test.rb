require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPassCardsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @other_app = %w[passA passB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @buyer, @holder = %w[购卡人 持卡人].map { |name| User.create!(platform: "wechat", nickname: name) }
    @buyer_token = issue(@buyer)
    @holder_token = issue(@holder)
    @path = api_mini_program_pass_cards_path(@program.appid)
  end

  test "reads cards by holder across apps rather than buyer, projects groups with legacy title fallback, and leaks no purchase info" do
    holder_other_app_token = issue(@holder, @other_app)
    purchase = build_purchase(user: @buyer, app: @other_app,
      snapshot: {
        name: "门诊卡", due: 30000, secret: "private",
        groups: { "clinic" => { "title" => "陪诊", "units" => 3 }, "legacy_care" => { "units" => 2 } }
      })
    card = PassCard.create!(pass_purchase: purchase, holder: @holder,
      activate_by: 30.days.from_now, activated_at: nil, expires_at: nil)

    freeze_time do
      assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
        get @path, headers: auth(@buyer_token)
        assert_response :ok
        assert_equal({ "items" => [], "next_before_id" => nil }, response.parsed_body)

        get @path, headers: auth(@holder_token)
        assert_response :ok
        assert_includes response.headers["Cache-Control"], "no-store"
        refute_includes response.body, "private"
        refute_includes response.body, purchase.number
        refute_includes response.body, "\"clinic\""

        body = response.parsed_body
        assert_equal %w[items next_before_id], body.keys.sort
        assert_nil body["next_before_id"]
        assert_equal [ {
          "id" => card.id,
          "name" => "门诊卡",
          "status" => card.status(Time.current),
          "activate_by" => card.activate_by.utc.iso8601(3),
          "activated_at" => nil,
          "expires_at" => nil,
          "groups" => [
            { "title" => "陪诊", "units" => 3, "remaining" => 3 },
            { "title" => "legacy_care", "units" => 2, "remaining" => 2 }
          ]
        } ], body["items"]

        get api_mini_program_pass_cards_path(@other_app.appid), headers: auth(holder_other_app_token)
        assert_response :ok
        assert_equal [ card.id ], response.parsed_body["items"].pluck("id")
      end
    end
  end

  test "paginates backward by before_id and rejects invalid query or GET body" do
    cards = 21.times.map do
      PassCard.create!(pass_purchase: build_purchase(user: @buyer, app: @program),
        holder: @holder, activate_by: 30.days.from_now)
    end

    get @path, headers: auth(@holder_token)
    assert_response :ok
    page1 = response.parsed_body
    assert_equal 20, page1["items"].size
    assert_equal page1["items"].last["id"], page1["next_before_id"]

    get @path, params: { before_id: page1["next_before_id"].to_s }, headers: auth(@holder_token)
    assert_response :ok
    page2 = response.parsed_body
    assert_equal 1, page2["items"].size
    assert_nil page2["next_before_id"]
    assert_equal cards.map(&:id).reverse, page1["items"].pluck("id") + page2["items"].pluck("id")

    get @path, params: { holder_id: @buyer.id }, headers: auth(@holder_token)
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]

    get @path, headers: auth(@holder_token), env: { "RAW_POST_DATA" => '{"holder_id":1}' }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
  end

  test "returns 409 pass_card_unavailable for invalid snapshot without leaking details" do
    bad_purchase = build_purchase(user: @buyer, app: @program,
      snapshot: { name: "门诊卡", due: 30000, secret: "private", groups: {} })
    PassCard.create!(pass_purchase: bad_purchase, holder: @holder, activate_by: 30.days.from_now)

    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @path, headers: auth(@holder_token)
      assert_response :conflict
      assert_equal "pass_card_unavailable", response.parsed_body["code"]
      assert_not response.parsed_body.key?("items")
      refute_includes response.body, "private"
    end

    zero_units = build_purchase(user: @holder, app: @program,
      snapshot: { name: "门诊卡", due: 30000, groups: { "clinic" => { "title" => "陪诊", "units" => 0 } } })
    PassCard.create!(pass_purchase: zero_units, holder: @buyer, activate_by: 30.days.from_now)
    get @path, headers: auth(@buyer_token)
    assert_response :conflict
    assert_equal "pass_card_unavailable", response.parsed_body["code"]
  end

  test "missing, expired, wrong app, revoked, disabled account and paused application never return cards" do
    PassCard.create!(pass_purchase: build_purchase(user: @buyer, app: @program),
      holder: @holder, activate_by: 30.days.from_now)

    get @path
    assert_response :unauthorized

    get api_mini_program_pass_cards_path(@other_app.appid), headers: auth(@holder_token)
    assert_response :unauthorized

    travel 31.days do
      get @path, headers: auth(@holder_token)
      assert_response :unauthorized
      assert_equal "session_expired", response.parsed_body["code"]
    end

    MiniProgramSession.new(@program, @holder_token).revoke!
    get @path, headers: auth(@holder_token)
    assert_response :unauthorized

    @holder_token = MiniProgramSession.issue!(UserApp.for_app(@program).find_by!(user: @holder)).fetch(:token)
    @holder.update!(status: "disabled")
    get @path, headers: auth(@holder_token)
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]

    @program.update!(status: "disabled")
    get @path, headers: auth(@holder_token)
    assert_response :forbidden
    assert_equal "disabled", response.parsed_body["status"]
  end

  test "counts only outstanding and confirmed entries, rejects corrupt buckets and negative balances before computing status" do
    card = PassCard.create!(pass_purchase: build_purchase(user: @buyer, app: @program), holder: @holder)
    %w[held confirmed returned closed].each { |state| entry(card, state) }
    get @path, headers: auth(@holder_token)
    assert_response :ok
    assert_equal 1, response.parsed_body["items"].sole["groups"].sole["remaining"]

    bad = entry(card, "held", "missing")
    get @path, headers: auth(@holder_token)
    assert_response :conflict
    assert_equal "pass_card_unavailable", response.parsed_body["code"]
    bad.update!(state: "closed")
    2.times { entry(card, "confirmed") }
    get @path, headers: auth(@holder_token)
    assert_response :conflict
  end

  test "returns the original ledger status for gifts, and never sends the redemption key" do
    card = PassCard.create!(pass_purchase: build_purchase(user: @buyer, app: @program), holder: @holder,
      gift_key: "private-gift", gift_until: 1.hour.from_now)
    get @path, headers: auth(@holder_token)
    assert_response :ok
    assert_equal "gifting", response.parsed_body["items"].sole["status"]
    assert_not_includes response.body, card.gift_key
    card.update!(holder: @buyer, gift_key: nil, gift_until: nil)
    get @path, headers: auth(@holder_token)
    assert_response :ok
    assert_empty response.parsed_body["items"]
  end

  private

  def entry(card, state, bucket = "clinic")
    card.pass_entries.create!(user: @holder, kind: "use", number: BusinessNumber.generate, state: state, bucket: bucket, units: 1)
  end

  def issue(user, app = @program)
    identity = UserApp.create!(app: app, user: user, openid: "test-#{app.appid}-#{user.id}")
    MiniProgramSession.issue!(identity).fetch(:token)
  end

  def auth(token)
    { "Authorization" => "Bearer #{token}" }
  end

  def build_purchase(user:, app:, state: "paid",
    snapshot: { name: "门诊卡", due: 30000, groups: { "clinic" => { "title" => "陪诊", "units" => 3 } } })
    offer = MarketingOffer.create!(name: "门诊卡", kind: "plan", enabled: true, terms: {})
    PassPurchase.create!(user: user, app: app, marketing_offer: offer, number: BusinessNumber.generate,
      state: state, paid: 30000, paid_at: Time.current, snapshot: snapshot)
  end
end
