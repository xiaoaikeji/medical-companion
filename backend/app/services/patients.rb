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

    def transaction(resolve_binding_ids: nil, &work)
      ApplicationRecord.uncached { locked_transaction(resolve_binding_ids, &work) }
    end

    private

    def locked_transaction(resolve_binding_ids)
      ApplicationRecord.transaction(requires_new: true) do
        app = App.wechat_mini_programs.lock("FOR SHARE").find_by(id: @app_id)
        raise Denied unless app&.accessible?

        session = MiniProgramSession.new(app, @token)
        if resolve_binding_ids
          # A verified hint only scopes the lock set. Never authorize from it.
          # Lock the current binding with its peers, not before them.
          hint = session.identity
          raise Denied unless hint
          MiniProgramLogin.check_account!(hint, hint.user)
          ids = resolve_binding_ids.call(hint.user_id) | [ hint.id ]
          locked = UserApp.where(user_id: hint.user_id, id: ids).order(:id).lock.pluck(:id)
          raise Denied unless locked == ids.sort
        end

        identity = session.identity(lock: true)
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
