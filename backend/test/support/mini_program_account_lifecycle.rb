require_relative "wechat_http_test"
require_relative "mini_program_staff_orders"

module MiniProgramAccountLifecycle
  extend ActiveSupport::Concern
  include WechatHttpTest
  include MiniProgramStaffOrders

  included do
    setup do
      install_wechat_stubs
      @entry = App.create!(provider: "wechat", appid: "exit_app", status: "active", appsecret: SecureRandom.hex)
      @account = User.create!(platform: "wechat")
      @identity = UserApp.create!(app: @entry, openid: SecureRandom.hex, user: @account)
      @auth = auth(@identity)
      @exchanges = []
      @openid = @identity.openid
      @stubs.get("/sns/jscode2session") do |env|
        @exchanges << env.params.fetch("appid")
        @exchange&.call
        @invalid ? response_for(errcode: 40029) : response_for(openid: @openid, unionid: @unionid)
      end
    end
    teardown { remove_wechat_stubs }
  end

  private

  def auth(binding)
    token = token_for(binding)
    headers_for(token).merge("X-Role-Version" => MiniProgramRole.new(binding.reload, token).state[:role_version])
  end

  def coupon(future: false, source: "claim")
    offer = MarketingOffer.create!(name: "演示优惠", kind: "coupon", enabled: true, terms: {})
    Coupon.create!(user: @account, app: @entry, marketing_offer: offer, source: source, state: "available",
      starts_at: future ? 1.day.from_now : 1.day.ago, expires_at: 3.days.from_now,
      snapshot: { name: "测试券", minimum: 600, discount: 250, scope: "all", points: false })
  end

  def grant(n)
    Points::Ledger.new(@account).grant!(key: SecureRandom.hex, source: "service", number: SecureRandom.hex,
      app: @entry, amount: n, remark: "测试赠分")
  end

  # Seed the real stored receipt format, without installing a delivery channel.
  def record_subscription!(identity: @identity, template: "work", kind: "once", decision: "accept")
    user = identity.user.reload
    receipt = Notifications::StaffSubscriptions::Grant.new(identity.app.id, identity.id, user.id, identity.openid,
      template, kind, SecureRandom.hex, Time.current, decision)
    ledger = Notifications::StaffSubscriptions::Ledger.new(user, identity, template, kind)
    ledger.record!(receipt)
    ledger
  end

  def progress!(status)
    @account.reload.update!(login_profile: { cancellation_request: { no: "261229101011", status: status,
      requested_at: 1.day.ago.iso8601(6), reason: "private" } })
  end

  def intent(app: @entry, headers: @auth)
    exercise("account/cancellation/intent", {}, app: app, headers: headers)
  end

  def decision(view)
    { confirmation: view.fetch("confirmation"), code: SecureRandom.hex, confirm_both_roles: true,
      waive_free_benefits: view.fetch("requires_waiver"), points: view.dig("check", "benefits", "available_points"),
      coupon_ids: view.fetch("free_coupons").pluck("id") }
  end

  def confirm_exit(input, **options)
    exercise("account/cancellation/confirm", input, **options)
  end

  def exercise(action, body, app: @entry, headers: @auth, status: :ok)
    post staff_path(action, app), headers: headers, as: :json, params: body
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/openid|unionid|secret|private|identity_id|user_id|session_version|proof|ticket|authorization|phone|mobile|subscriptions/i, response.body)
    response.parsed_body
  end
end
