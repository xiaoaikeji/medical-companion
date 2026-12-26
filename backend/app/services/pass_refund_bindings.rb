# A pass or benefit request can come from another app. Lock only the
# owner's relevant bindings in id order before User, then authorize
# against the locked record.
class PassRefundBindings
  def self.owned(session, scope)
    raise Patients::Denied unless session.is_a?(Patients::Session)
    keys = nil
    resolve = lambda do |user_id|
      keys = binding_keys(hint(scope.where(user_id: user_id)), nil)
      keys.fetch(:bindings).map(&:first)
    end
    session.transaction(resolve_binding_ids: resolve) do |buyer, identity|
      raise Patients::Denied unless keys.fetch(:user) == buyer.id
      with_record(scope, keys, nil) { |row| yield row, identity }
    end
  end

  def self.review(scope, number, reviewer: nil, &block)
    ApplicationRecord.uncached do
      ApplicationRecord.transaction do
        row = hint(scope)
        raise Payments::DeliveryError, "找不到原购卡单" if !row && scope.klass == PassPurchase
        PassSales::Review.authorize!(row, reviewer) if reviewer
        keys = binding_keys(row, number)
        ids = keys.fetch(:bindings).map(&:first)
        locked = UserApp.where(user_id: keys.fetch(:user), id: ids).order(:id).lock("FOR SHARE").pluck(:id)
        raise Patients::Denied unless locked == ids
        with_record(scope, keys, number, &block)
      end
    end
  end

  def self.hint(scope)
    fields = scope.klass == PassPurchase ? %i[payment refund] : %i[details]
    scope.select(:id, :user_id, :app_id, *fields).take
  end

  def self.latest_request(order) = order.pass_returns.last

  def self.binding_keys(row, number)
    raise Patients::Denied unless row
    if row.is_a?(PassPurchase)
      payer = row.payment["identity_id"]
      item = row.refund_items.find { |r| r["refund_no"] == number } if number
    elsif number
      latest = latest_request(row)
      item = latest if latest&.dig("number") == number
    end
    applicant = item&.dig("identity_id")
    own = UserApp.where(user_id: row.user_id)
    origin = own.where(provider: "wechat", appid: App.where(id: row.app_id).select(:appid))
    linked = origin.or(own.where(id: [ payer, applicant ].compact)).order(:id)
    { user: row.user_id, origin: row.app_id, payer: payer, applicant: applicant,
      bindings: linked.pluck(:id, :provider, :appid, :openid) }
  end

  def self.with_record(scope, keys, number)
    receiver = scope.klass == PassPurchase ? PassSales::Payment : Appointments::PaymentReceiver
    receiver.locked(scope.where(user_id: keys.fetch(:user))) do |order|
      unless binding_keys(order, number) == keys
        raise Catalog::Error, "原单或关联账号已变化，请重新核实"
      end
      yield order
    end
  end
  private_class_method :hint, :latest_request, :binding_keys, :with_record
end
