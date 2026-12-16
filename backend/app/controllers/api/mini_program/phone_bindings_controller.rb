module Api
  module MiniProgram
    class PhoneBindingsController < BaseController
      def create
        mobile = Wechat::MiniProgramLoginClient.new.phone_number(@app, params[:code])

        with_current_user do
          @user.verify_mobile!(mobile)
          Notifications::GroupNotice.publish("phone_authorized", @user,
            idempotency_key: Digest::SHA256.hexdigest([ @app.appid, params[:code] ].to_json)) do
            { occurred_at: @user.mobile_verified_at, app: @app.display_name, user_no: @user.user_no, phone_tail: mobile.last(4) }
          end
        end
        render_profile
      end
    end
  end
end
