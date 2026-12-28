module Admins
  class WithdrawalSettingsController < BaseController
    before_action -> { head :forbidden unless user_access.manage_withdrawals? }

    def show
      @form = Withdrawals::Rules.current
    rescue Catalog::Error => error
      redirect_to admins_root_path, alert: error.message
    end

    def update
      values = params.expect(withdrawal: [ :revision, :minimum, :limit, :fee, :compensation, :wechat, :bank, { wechat_fields: [], bank_fields: [] } ])
      @form = Withdrawals::Rules.new(values)
      @form.save!(current_admin)
      redirect_to admins_withdrawal_settings_path, notice: "提现设置已保存", status: :see_other
    rescue Patients::Denied, ActiveRecord::RecordNotFound
      head :forbidden
    rescue Catalog::Error => error
      @form.errors.add(:base, error.message) if @form.errors.empty?
      render :show, status: :unprocessable_content
    end
  end
end
