module Admins
  # Global business settings have no account selector. Only a template
  # administrator may carry the selected account back to the binding list.
  class BuyerNoticesController < BaseController
    before_action :authorize_notices
    rescue_from Directory::Change::Denied, with: -> { head :forbidden }

    def show
      @notice_fields = Directory::BuyerNoticeFields.new(current_admin)
    end

    def update
      @notice_fields = Directory::BuyerNoticeFields.new(current_admin, values: params[:buyer_rule], tokens: params[:buyer_token])
      edits = @notice_fields.edits!
      Directory::Change.new(actor: current_admin, revision: nil).settings(edits)
      redirect_to @return_path || admins_buyer_notices_path, notice: (edits.empty? ? "设置没有变化" : "提醒设置已保存"), status: :see_other
    rescue Directory::Change::Conflict => error
      failed(error.message)
    rescue ActiveRecord::ActiveRecordError
      failed("未保存，配置和历史均保留原值，请核对后重试")
    end

    private

    def authorize_notices
      @manage = Directory::Change.manage?(user_access, current_admin)
      return head :forbidden unless @manage || (action_name == "show" && directory_readable?)
      return unless params.key?(:from_templates) || params.key?(:app_id)
      return head :forbidden unless user_access.global_admin? && params[:from_templates] == "1"

      account = App.wechat_official_accounts.find(Directory.id(params[:app_id])) if params[:app_id].present?
      @return_path = admins_template_messages_path(app_id: account&.id)
      @context = { from_templates: "1", app_id: account&.id }
    end

    def failed(message)
      @error = message
      render :show, status: :unprocessable_content
    end
  end
end
