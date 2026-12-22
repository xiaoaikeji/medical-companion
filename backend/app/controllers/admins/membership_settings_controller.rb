module Admins
  class MembershipSettingsController < BaseController
    include MembershipConfiguration

    def show
    end

    def update
      input = params.expect(membership: %i[version basis mode reason])
      if params[:membership].key?(:levels)
        redirect_to admins_membership_levels_path, alert: "等级已移到#{Memberships.label}等级，请在列表中编辑。", status: :see_other
        return
      end
      @reason, @basis, @mode = input.values_at(:reason, :basis, :mode)
      publish_configuration(input, basis: @basis, mode: @mode)
      redirect_to admins_membership_settings_path, notice: "已保存#{Memberships.label}设置", status: :see_other
    rescue Memberships::Denied
      raise
    rescue Memberships::Conflict
      redirect_to admins_membership_settings_path, alert: "会员规则已更新，请核对后再保存", status: :see_other
    rescue Memberships::Error, ActiveRecord::ActiveRecordError => error
      flash.now[:alert] = error.is_a?(Memberships::Error) ? error.message : "保存失败，原设置未更改"
      render :show, status: :unprocessable_content
    end
  end
end
