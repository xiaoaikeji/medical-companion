module Appointments
  # Both sessions and staff must acquire the relevant UserApps in id order
  # before the buyer. The unlocked read only identifies candidate bindings.
  # The original session check and the locked segment still authorize the work.
  class OvertimeRefundBindings
    def initialize(id, segment, number = nil)
      @id, @segment, @number = Directory.id(id), Directory.id(segment), number
    end

    def owned(session)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      resolve = lambda do |user_id|
        prepare(Order.where(user_id: user_id))
      end
      session.transaction(resolve_binding_ids: resolve) do |buyer, identity|
        with_segment(Order.where(user_id: buyer.id)) { |parent, row| yield parent, row, identity }
      end
    end

    # Called inside UserAccess.with_order_handler, including for an approved
    # refund's first handoff. Do not consult live bindings for later receipts.
    def review(scope, &block)
      ids = prepare(scope)
      locked = UserApp.where(user_id: @keys.fetch(:buyer), id: ids).order(:id).lock("FOR SHARE").pluck(:id)
      raise Patients::Denied unless locked == ids
      with_segment(scope, &block)
    end

    private

    def prepare(scope)
      parent = scope.appointments.where(id: @id).select(:user_id, :app_id).take
      raise Patients::Denied unless parent
      row = scope.for_parents(@id).where(id: @segment, user_id: parent.user_id, app_id: parent.app_id)
        .select(:user_id, :app_id, :payment, :refund).take
      raise Patients::Denied unless row
      @keys = bindings(row)
      @keys.fetch(:links).map(&:first)
    end

    def bindings(row)
      applicant = row.overtime_refunds.find { |r| r["refund_no"] == @number }&.dig("identity_id") if @number
      payer = row.payment["identity_id"]
      own = UserApp.where(user_id: row.user_id)
      origin = own.where(provider: "wechat", appid: App.where(id: row.app_id).select(:appid))
      links = origin.or(own.where(id: [ payer, applicant ].compact)).order(:id)
      { buyer: row.user_id, app: row.app_id, payer: payer, applicant: applicant,
        links: links.pluck(:id, :provider, :appid, :openid) }
    end

    def with_segment(scope)
      parents = scope.appointments.where(id: @id, user_id: @keys.fetch(:buyer))
      PaymentReceiver.locked(parents) do |parent|
        row = OvertimeLedger.new(parent).rows.find { |r| r.id == @segment }
        raise Patients::Denied unless row && row.user_id == parent.user_id && row.app_id == parent.app_id &&
          scope.supplements.exists?(row.id)
        # Do not acquire a newly substituted binding while holding the buyer.
        raise Catalog::Error, "本段申请或付款账号已变化，请重新核实" unless bindings(row) == @keys
        yield parent, row
      end
    end
  end
end
