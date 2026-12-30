module Admins
  class ReviewSettingsController < BaseController
    before_action -> { head :forbidden unless Directory::Change.manage?(user_access, current_admin) }

    def show
      record = Setting.find_by(key: "reviews")
      @values = Appointments::ReviewRules.read(record)
      @revision = Appointments::ReviewRules.version(record)
    end

    def update
      input = params.expect(review_rules: %i[revision submit_days edit_hours low_stars])
      Appointments::ReviewRules.save!(current_admin, input[:revision], input.to_h)
      redirect_to admins_review_settings_path, notice: "评价设置已保存", status: :see_other
    rescue Patients::Denied, ActiveRecord::RecordNotFound
      head :forbidden
    rescue Catalog::Error => error
      @revision, @values = input[:revision], input
      if error.is_a?(Appointments::ReviewSettings::InvalidField)
        @invalid_field = error
      else
        flash.now[:alert] = error.message
      end
      render :show, status: :unprocessable_content
    end
  end
end
