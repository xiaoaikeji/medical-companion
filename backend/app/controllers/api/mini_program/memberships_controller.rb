module Api
  module MiniProgram
    class MembershipsController < BaseController
      prepend_before_action -> { head :not_found unless Memberships.enabled? }
      rescue_from Memberships::Error do |error|
        render_error(:conflict, "membership_conflict", error.message)
      end
      rescue_from Memberships::Denied, with: -> { head :forbidden }

      def show
        render json: Memberships::Account.read(@user).status
      end

      def create
        return head :bad_request if params.key?(:user_id) || params.key?(:cents) || params.key?(:outcome)

        data = Rails.application.message_verifier(:membership).verified(params[:confirmation].to_s, purpose: purpose)
        raise Memberships::Conflict, "请重新核对报价" unless data

        order = nil
        User.transaction do
          Memberships::Rules.current(lock: true)
          with_current_user do
            Memberships::Account.write(@user) do |account|
              account.confirm!(number: data["number"], offer: data["offer"], app: @app)
              order = account.records.find_by!(number: data["number"])
            end
          end
        end
        render json: { number: order.number, state: order.state, due: order.cents }
      end

      def quote
        offer = Memberships::Account.read(@user).quote(params[:target])
        data = { "number" => SecureRandom.uuid, "offer" => offer }
        token = Rails.application.message_verifier(:membership).generate(data, purpose: purpose, expires_in: 15.minutes)
        render json: { offer: offer, confirmation: token }
      end

      private

      def purpose = "membership/#{@app.id}/#{@identity.id}/#{@user.id}"
    end
  end
end
