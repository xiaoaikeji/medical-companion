module Admins
  class ComplaintSettingsController < BaseController
    before_action -> { head :forbidden unless Directory::Change.manage?(user_access, current_admin) }

    def show
      record = Setting.find_by(key: "reviews")
      @hours = Appointments::ComplaintRules.read(record)
      @revision = Appointments::ComplaintRules.version(record)
    end

    def update
      input = params.expect(complaint_rules: %i[revision respond_hours resolve_hours])
      Appointments::ComplaintRules.save!(current_admin, input[:revision], input.to_h)
      redirect_to admins_complaint_settings_path, notice: "投诉时限已保存", status: :see_other
    rescue Patients::Denied, ActiveRecord::RecordNotFound
      head :forbidden
    rescue Catalog::Error => error
      @revision, @hours = input[:revision], input
      if error.is_a?(Appointments::ReviewSettings::InvalidField)
        @invalid_field = error
      else
        flash.now[:alert] = error.message
      end
      render :show, status: :unprocessable_content
    end
  end
end
