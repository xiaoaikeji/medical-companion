module Admins
  module MarketingAccess
    extend ActiveSupport::Concern
    included do
      before_action :marketing_scope
      rescue_from Catalog::Error, with: ->(e) { render plain: e.message, status: :unprocessable_content }
      rescue_from Marketing::Denied, Catalog::Denied, with: -> { head :forbidden }
    end

    private

    def marketing_scope
      @kind = request.path_parameters[:kind]
      return head :not_found unless Marketing.enabled?(@kind)

      @coupon = @kind == "coupon"
      @rights = Marketing.access(@kind, current_admin, user_access)
      needed = case controller_name
      when "marketing_settings" then %i[configure]
      when "benefits"
        action_name == "adjust" ? [ :records, @coupon ? :replace : :extend ] : %i[records]
      else
        case action_name
        when "index" then %i[offers]
        when "issue", "recipients" then %i[offers records issue]
        else %i[offers manage]
        end
      end
      head :forbidden unless (needed - @rights).empty?
    end

    def marketing_error(error)
      if error.is_a?(Marketing::Denied) || error.is_a?(Catalog::Denied)
        raise error
      elsif error.is_a?(ActiveRecord::RecordInvalid)
        error.record.errors.full_messages.join("，")
      elsif error.is_a?(ActiveRecord::ActiveRecordError)
        "未保存，请刷新后重试"
      else
        error.message
      end
    end
  end
end
