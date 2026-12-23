module Patients
  class Denied < StandardError; end
  class Conflict < StandardError; end

  # Only verified, current WeChat mini-program sessions may act as an owner.
  # Never accept an admin, a raw user_id or an identity from a previous read.
  class Session
    def initialize(app:, token:)
      @app_id = app.id
      @token = token
    end

    def inspect = "#<Patients::Session>"

    def transaction(&work)
      ApplicationRecord.uncached { locked_transaction(&work) }
    end

    private

    def locked_transaction
      ApplicationRecord.transaction(requires_new: true) do
        app = App.wechat_mini_programs.lock("FOR SHARE").find_by(id: @app_id)
        raise Denied unless app&.accessible?

        identity = MiniProgramSession.new(app, @token).identity(lock: true)
        raise Denied unless identity

        MiniProgramLogin.check_account!(identity, identity.user)
        yield identity.user, identity
      end
    rescue MiniProgramLogin::AccountDisabled, ActiveRecord::RecordNotFound
      raise Denied, "账号或档案不可用", cause: nil
    rescue ActiveRecord::Encryption::Errors::Base
      raise Denied, "暂时无法核验证件资料", cause: nil
    end
  end
end
