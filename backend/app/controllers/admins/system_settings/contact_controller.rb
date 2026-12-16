module Admins
  class SystemSettings::ContactController < BaseController
    before_action :require_super_admin!

    def edit
      @settings = ContactSettings.new
    end

    def update
      @settings = ContactSettings.new
      input = params.expect(contact: [ :revision, *ContactSettings::FIELDS.map(&:to_sym) ])
      if @settings.save(input, actor: current_admin, request: request)
        redirect_to edit_admins_system_settings_contact_path, notice: "在线客服已保存", status: :see_other
      else
        render :edit, status: :unprocessable_content
      end
    end
  end
end
