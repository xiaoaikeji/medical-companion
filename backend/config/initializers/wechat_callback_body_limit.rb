# Bound the original bytes before Rails instrumentation reads JSON parameters.
class WechatCallbackBodyLimit
  PAYMENT = 2.megabytes
  OFFICIAL_ACCOUNT = 128.kilobytes

  def initialize(app)
    @app = app
  end

  def call(env)
    return @app.call(env) unless env["REQUEST_METHOD"] == "POST"

    path = ActionDispatch::Journey::Router::Utils.normalize_path(env.fetch("PATH_INFO"))
    limit = if path.start_with?("/api/wechat/pay/")
      PAYMENT
    elsif path.start_with?("/api/wechat/official_accounts/")
      OFFICIAL_ACCOUNT
    end
    return @app.call(env) unless limit
    return too_large if env["CONTENT_LENGTH"].to_i > limit

    bytes = env["rack.input"]&.read(limit + 1).to_s
    return too_large if bytes.bytesize > limit

    env["CONTENT_LENGTH"] = bytes.bytesize.to_s
    env["rack.input"] = StringIO.new(bytes)
    @app.call(env)
  end

  private

  def too_large = [ 413, { "content-length" => "0", "cache-control" => "no-store" }, [] ]
end

Rails.application.config.middleware.insert_before 0, WechatCallbackBodyLimit
