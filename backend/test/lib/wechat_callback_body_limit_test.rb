require "test_helper"

class WechatCallbackBodyLimitTest < ActiveSupport::TestCase
  test "both callbacks reject oversized bodies with or without a declared length" do
    middleware = WechatCallbackBodyLimit.new(->(_) { flunk "oversized callback reached Rails" })
    { "/api/wechat/pay/v3/config/payment" => 2.megabytes,
      "/api/wechat/official_accounts/account/messages" => 128.kilobytes }.each do |path, limit|
      env = Rack::MockRequest.env_for(path, method: "POST", input: "a" * (limit + 1))
      assert_equal 413, middleware.call(env).first
      env.delete("CONTENT_LENGTH")
      assert_equal 413, middleware.call(env).first
    end
  end

  test "the application receives the original signed bytes at the limit" do
    data = "x".b * 128.kilobytes
    middleware = WechatCallbackBodyLimit.new(->(env) { [ 200, {}, [ env.fetch("rack.input").read ] ] })
    env = Rack::MockRequest.env_for("/api/wechat/official_accounts/test/messages", method: "POST", input: data)
    assert_equal [ 200, {}, [ data ] ], middleware.call(env)
  end

  test "an empty callback reaches normal payload validation" do
    middleware = WechatCallbackBodyLimit.new(->(env) { [ 200, {}, [ env.fetch("rack.input").read ] ] })
    env = Rack::MockRequest.env_for("/api/wechat/pay/v3/config/payment", method: "POST")
    env.delete("rack.input")
    assert_equal [ 200, {}, [ "" ] ], middleware.call(env)
  end
end
