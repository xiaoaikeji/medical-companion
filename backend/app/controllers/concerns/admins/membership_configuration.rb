module Admins
  module MembershipConfiguration
    extend ActiveSupport::Concern

    included do
      before_action :load_configuration
      rescue_from Memberships::Denied, with: -> { head :forbidden }
    end

    private

    def load_configuration
      return head :not_found unless Memberships.enabled?
      if controller_name == "membership_levels"
        return head :forbidden unless Memberships.allowed?(current_admin, user_access, :levels)
        @manage = Memberships.allowed?(current_admin, user_access, :manage_levels)
        return head :forbidden unless @manage || action_name == "index"
      else
        return head :forbidden unless Memberships.allowed?(current_admin, user_access, :configure)
      end

      @rules = Memberships::Rules.current
    end

    def publish_configuration(input, basis: @rules.basis, mode: @rules.mode, levels: @rules.levels, change: nil)
      version = input[:version]
      raise ActionController::BadRequest unless version.is_a?(String) && version.match?(/\A\d{1,12}\z/)

      Memberships::Rules.publish!(actor: current_admin, version: version.to_i,
        basis: basis, mode: mode, levels: levels, reason: input[:reason], change: change, confirmation: params[:subsidy_confirmation])
    end
  end
end
