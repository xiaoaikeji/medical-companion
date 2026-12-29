module Admins
  # Global business settings have no account selector. Only a template
  # administrator may carry the selected account back to the binding list.
  class BuyerNoticesController < BaseController
    before_action :authorize_notices
    rescue_from Directory::Change::Denied, with: -> { head :forbidden }

    def show
      return render_field if @field
      @notice_fields = Directory::BuyerNoticeFields.new(current_admin)
    end

    def update
      @notice_fields = Directory::BuyerNoticeFields.new(current_admin, values: params[:buyer_rule], tokens: params[:buyer_token])
      edits = @notice_fields.edits!
      if @return_path
        expected = [ @field || Directory::BuyerNoticeRules::RETRY ]
        unless params[:buyer_rule].keys == expected && params[:buyer_token].keys == expected
          raise Directory::Change::Conflict, "请刷新后逐项调整提醒"
        end
      end
      Directory::Change.new(actor: current_admin, revision: nil).settings(edits, system: @return_path.present?)
      message = edits.empty? ? "设置没有变化" : "提醒设置已保存"
      return render_field if @field
      if @return_path && request.xhr?
        flash[:notice] = message
        return render json: { redirect: @return_path }
      end
      redirect_to @return_path || admins_buyer_notices_path, notice: message, status: :see_other
    rescue Directory::Change::Conflict => error
      failed(error.message)
    rescue ActiveRecord::ActiveRecordError
      failed("未保存，配置和历史均保留原值，请核对后重试")
    end

    private

    def authorize_notices
      @manage = Directory::Change.manage?(user_access, current_admin)
      return head :forbidden unless @manage || (action_name == "show" && directory_readable?)
      return unless params.key?(:from_templates) || params.key?(:app_id) || params.key?(:field) || request.format.json?
      return head :forbidden unless user_access.global_admin? && params[:from_templates] == "1"

      account = App.wechat_official_accounts.find(Directory.id(params[:app_id])) if params[:app_id].present?
      @return_path = admins_template_messages_path(app_id: account&.id)
      @context = { from_templates: "1", app_id: account&.id }
      return unless request.format.json? || params.key?(:field)
      valid = Directory::Change::NOTICE_EVENTS.key?(params[:field]) || Directory::BuyerNoticeRules::EVENTS.key?(params[:field])
      return head :bad_request unless request.format.json? && valid

      @field = params[:field]
    end

    def render_field(error = nil)
      state = Setting.uncached do
        actor = Admin.find(current_admin.id)
        raise Directory::Change::Denied unless UserAccess.new(actor).global_admin?
        Directory::BuyerNoticeFields.new(actor).inline(@field)
      end
      render json: state.merge(error: error), status: error ? :unprocessable_content : :ok
    end

    def failed(message)
      return render_field(message) if @field
      if @return_path && request.xhr?
        return render json: { error: message, invalid: message.include?("间隔的分钟数") }, status: :unprocessable_content
      end
      @error = message
      render :show, status: :unprocessable_content
    end
  end
end
