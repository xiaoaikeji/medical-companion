module Admins
  class SessionsController < Devise::SessionsController
    layout "admin_auth"
    prepend_before_action :open_dashboard_if_signed_in, only: :new
    rate_limit to: 120, within: 1.minute, name: "source", only: :create,
      by: -> { IpLocation.client_address(request) }, with: :login_throttled
    rate_limit to: 12, within: 1.minute, name: "account-source", only: :create,
      by: :login_bucket, with: :login_throttled

    def create
      super do |admin|
        Log.record!(action: "admin.sign_in", category: "security", actor: admin, request: request)
      end
    end

    def destroy
      Log.record!(action: "admin.sign_out", category: "security", actor: current_admin, request: request) if current_admin
      super
    end

    protected

    def after_sign_in_path_for(_resource) = admins_root_path
    def after_sign_out_path_for(_resource) = new_admin_session_path

    private

    def open_dashboard_if_signed_in
      redirect_to admins_root_path if request.get? && request.format.html? && admin_signed_in?
    end

    def login_bucket
      username = sign_in_params[:username].to_s.strip.downcase
      "#{IpLocation.client_address(request)}:#{Digest::SHA256.hexdigest(username)}"
    end

    def login_throttled
      self.resource = resource_class.new
      flash.now[:alert] = "登录请求过于频繁，请在一分钟后重试"
      response.set_header("Retry-After", "60")
      render :new, status: :too_many_requests
    end
  end
end
