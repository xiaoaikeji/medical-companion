module Api
  module MiniProgram
    class AccountClosuresController < CancellationPreviewsController
      wrap_parameters false
      rescue_from InvalidInput, JSON::ParserError do
        render_error(:bad_request, "invalid_account_closure", "请核对本次注销确认及权益清单")
      end
      rescue_from AccountClosure::Unverified do
        render_error(:forbidden, "identity_unverified", "请重新核验当前微信身份")
      end
      rescue_from AccountClosure::Changed, Points::Error, ActiveRecord::RecordNotUnique do
        render_error(:conflict, "cancellation_changed", "注销事项已变化，请重新核对")
      end
      rescue_from ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked, ActiveRecord::RecordInvalid,
          ActiveRecord::SerializationFailure, ActiveRecord::RecordNotFound, TypeError, ArgumentError, KeyError, RangeError do
        render_error(:conflict, "cancellation_unavailable", "暂时无法核实注销事项")
      end

      def intent
        input!(false)
        render json: locked { |_operation, view| view }
      end

      def create
        input = submission!
        progress = locked do |operation, view|
          if view[:next_step] == "progress"
            view[:check].fetch(:progress)
          else
            operation.match!(input)
            nil
          end
        end
        return render json: progress, status: :accepted if progress

        provider = Wechat::MiniProgramLoginClient.new
        proof = provider.identity(@app, input.fetch("code"))
        result = locked { |operation, _view| operation.close!(input, provider, proof) }
        render json: result
      end

      private

      def locked
        owner, identity = @user.id, @identity.id
        ApplicationRecord.uncached do
          ApplicationRecord.transaction(requires_new: true) do
            @app.lock!("FOR SHARE")
            raise MiniProgramLogin::Disabled unless @app.accessible?
            bindings = UserApp.where(user_id: owner).order(:id).lock.to_a
            require_session(lock: true)
            raise MiniProgramSession::Expired unless @user.id == owner && @identity.id == identity
            role = MiniProgramRole.new(@identity, session_token, lock: true)
            role.verify!(role.state.fetch(:role), role_version)
            operation = AccountClosure::Operation.new(@app, @user, @identity, bindings, role_version)
            yield operation, operation.intent(report(nil))
          end
        end
      end

      def submission!
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless body.is_a?(Hash) && body.keys.sort ==
          %w[code confirm_both_roles confirmation coupon_ids points waive_free_benefits]
        code = body["code"]
        raise InvalidInput unless code.is_a?(String) && code.bytesize.between?(1, 512) && !code.match?(/[[:space:][:cntrl:]]/) &&
          body["confirm_both_roles"] == true && [ true, false ].include?(body["waive_free_benefits"])
        selection!(body.slice("confirmation", "coupon_ids", "points"))
        body
      end
    end
  end
end
