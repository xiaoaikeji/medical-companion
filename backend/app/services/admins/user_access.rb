module Admins
  # Resolve once per request, never from request parameters. A project may replace
  # .policy in to_prepare. Only explicit :all is unbounded; a bad grant never is.
  class UserAccess
    DEFAULT_POLICY = ->(_admin) {
      { app_ids: :all, user_ids: :all, fields: %i[mobile profile identifiers visits], sync_fans: true }
    }

    class_attribute :policy, instance_accessor: false, default: DEFAULT_POLICY

    def initialize(admin)
      @admin = admin
      @approve_recovery = admin.enabled? && admin.approve_commission_recovery?
      @correct_recovery = admin.enabled? && admin.correct_commission_recovery?
      @review_withdrawals = admin.enabled? && admin.review_withdrawals?
      @handle_transfers = admin.enabled? && admin.handle_transfers?
      @withdrawals = admin.enabled? && admin.view_withdrawals?
      @configure_withdrawals = admin.enabled? && admin.configure_withdrawals?
      @financial = admin.enabled? && admin.view_financial_records?
      @order_handler = admin.enabled? && admin.role.in?(%w[customer_service operator super_admin])
      @statistics = true
      @super_admin = admin.enabled? && admin.super_admin?
      grant = self.class.policy&.call(admin) if admin.enabled? && Admin::ROLES.key?(admin.role)
      return unless grant.is_a?(Hash) && valid_ids?(grant[:app_ids]) && valid_ids?(grant[:user_ids])

      @statistics = grant.fetch(:statistics, true) == true
      @mask_mobile = grant[:mask_mobile] == true
      @app_ids = grant[:app_ids]
      @user_ids = grant[:user_ids]
      @fields = grant[:fields] if grant[:fields].is_a?(Array)
      @sync_fans = grant[:sync_fans] == true
    end

    def apps
      @app_ids == :all ? App.all : App.where(id: @app_ids || [])
    end

    def identities
      rows = UserApp.joins(:app)
      rows = rows.where(apps: { id: @app_ids || [] }) unless @app_ids == :all
      @user_ids == :all ? rows : rows.where(user_id: @user_ids || [])
    end

    def users
      rows = @user_ids == :all ? User.all : User.where(id: @user_ids || [])
      @app_ids == :all ? rows : rows.where(id: identities.select(:user_id))
    end

    # System administration alone is not a business grant. Compatibility
    # scopes restrict both the buyer and the app that originated each order.
    def read_orders?
      (@user_ids == :all || @user_ids.present?) && (@app_ids == :all || @app_ids.present?) &&
        (@app_ids == :all || apps.wechat_mini_programs.exists?)
    end

    def self.with_order_handler(admin)
      raise Patients::Denied unless admin.is_a?(Admin) && admin.persisted?
      Order.uncached do
        Order.transaction(requires_new: true) do
          actor = Admin.lock("FOR SHARE").find(admin.id)
          Setting.lock("FOR SHARE").find_by!(key: "admin_user_access:#{actor.id}")
          access = Admins::UserAccess.new(actor)
          raise Patients::Denied unless access.coordinate_orders?
          yield access.orders, actor
        end
      end
    end

    def approve_recovery? = @approve_recovery && coordinate_orders?
    def correct_recovery? = @correct_recovery && coordinate_orders?
    def read_commissions? = @financial && read_orders?

    def read_withdrawals? = @withdrawals && @financial && read_orders?
    def review_withdrawals? = @review_withdrawals && read_withdrawals?
    def handle_transfers? = @handle_transfers && read_withdrawals?
    def manage_withdrawals? = @configure_withdrawals && global?

    def withdrawals
      return Withdrawal.none unless read_withdrawals?
      Withdrawal.where(app_id: apps.wechat_mini_programs.select(:id), user_id: users.select(:id))
    end

    # Use the original credit, never the person’s current account binding.
    def taker_withdrawals(id)
      original = commission_orders.where("details#>>'{commission,taker_id}' = ?", id.to_s)
      compensation = compensation_orders.where("details#>>'{cancellation,taker_id}' = ?", id.to_s)
      credits = Fund.where(kind: Fund::COMMISSION, order_id: original.select(:id))
        .or(Fund.where(kind: Fund::COMPENSATION, order_id: compensation.select(:id)))
      withdrawals.where(user_id: credits.select(:user_id))
    end

    def compensation_orders
      return Order.none unless read_commissions?
      receipts = Fund.where(kind: Fund::COMPENSATION).where("funds.order_id = orders.id")
        .where("funds.user_id::text = orders.details#>>'{cancellation,taker_user_id}'")
      receipts = receipts.where(user_id: users.select(:id)) unless global?
      orders.appointments.where(status: "cancelled").where(receipts.arel.exists)
    end

    def commission_orders
      return Order.none unless read_commissions?
      scope = orders.where(status: "completed").where("jsonb_typeof(details->'commission') = 'object'")
      return scope if global?
      scope.where("details->>'commission_payee_id' IN (?)", users.select("users.id::text"))
    end

    def coordinate_orders? = @order_handler && read_orders?

    def review_cards?
      coordinate_orders? && (%i[records refund] - Marketing.access("plan", @admin, self)).empty?
    end

    def review_memberships?
      coordinate_orders? && Memberships.policy == PeizhenMemberships && (%i[read review] - Memberships.access(@admin, self)).empty?
    end

    def orders
      return Order.none unless read_orders?

      rows = Order.where(app_id: apps.wechat_mini_programs.select(:id))
      rows = rows.where(user_id: @user_ids) unless @user_ids == :all
      @app_ids == :all ? rows : rows.where(user_id: identities.select(:user_id))
    end

    def all_users_in_scope? = @user_ids == :all
    def global? = @app_ids == :all && all_users_in_scope?
    def statistics? = @statistics
    def mobile? = field?(:mobile)

    def mobile_for(user)
      return unless mobile? && (number = user.verified_mobile.presence)
      return number unless @mask_mobile

      number.length > 7 ? "#{number.first(3)}****#{number.last(4)}" : "****"
    end

    def profile? = @app_ids == :all && field?(:profile)
    def identifiers? = @super_admin && field?(:identifiers)
    def visits? = field?(:visits)

    def global_admin? = @super_admin && global?

    # A sync can merge linked identities in other apps, not just this account.
    def sync_fans? = global_admin? && @sync_fans

    private

    def field?(key) = @fields&.include?(key)

    def valid_ids?(ids)
      ids == :all || (ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) && id.positive? })
    end
  end
end
