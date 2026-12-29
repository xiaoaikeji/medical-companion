# Recover a single original transaction without borrowing a buyer's session.
# A query/close goes through Payments and the same verified receiver as a push.
class PurchasePaymentSweep
  def self.run
    failures = []
    if Memberships.policy == PeizhenMemberships
      scan(MembershipRecord.fees.where(state: %w[created paying]).where("expires_at <= ? OR payment_no IS NOT NULL", Time.current), failures)
    end
    if Marketing.plans == PeizhenMarketing
      scan(PassPurchase.where(state: "reserved").where.not(app_id: nil).where("snapshot->>'payment_deadline' IS NOT NULL"), failures)
    end
    failures
  end

  def self.scan(scope, failures)
    scope.find_each do |purchase|
      new(purchase).check!
    rescue StandardError => error
      Rails.logger.warn("Purchase payment check deferred (#{purchase.class.name} #{purchase.id}, #{error.class.name})")
      failures << purchase.id
    end
  end
  private_class_method :scan

  def initialize(purchase)
    @fee = purchase.is_a?(MembershipRecord)
    @scope = (@fee ? MembershipRecord.fees : PassPurchase.all).where(id: purchase.id)
    @number = purchase.payment_no
  end

  # Checkout cannot start a second attempt or change the amount during I/O.
  # Do not hold the account or purchase row lock across channel calls.
  def check!
    if @number
      Payments::OrderLock.try_synchronize(:checkout, @number) do
        action = decide
        if action
          gateway = Payments.new(http: PurchasePaymentChannel.transport!)
          action == :close ? gateway.close(@number) : gateway.query(@number)
        end
        true
      end
    else
      decide
    end
  end

  # A number may have been reserved before the attempt transaction. Missing
  # evidence, an interrupted send or an ambiguous rejection cannot release it.
  def self.unsubmitted?(row)
    data = row.payment
    return false unless row.paid.nil? && row.paid_at.nil? && data.is_a?(Hash)
    return data.empty? if row.payment_no.nil?
    return false if %w[issue verified paid_at transaction_no paid_cents prepay_id prepay_expires_at].any? { |k| data.key?(k) }
    if data["prepay_attempted"] == false
      %w[prepay_attempt prepay_outcome trade_state checkout_request].none? { |k| data.key?(k) }
    else
      data["prepay_attempted"] == true && data["prepay_attempt"].present? &&
        data["prepay_outcome"] == "rejected" && data["trade_state"] == "NOTPAY"
    end
  end

  private

  def locked(&block)
    @fee ? MembershipFees::Account.locked(@scope, &block) : PassSales::Payment.locked(@scope, &block)
  end

  def decide
    locked do |row, account|
      next unless row.payment_no == @number && row.state.in?(@fee ? %w[created paying] : %w[reserved])
      data = row.payment
      next if data["issue"].present? || data["transaction_no"] || data["paid_at"] || data["paid_cents"] || data["verified"]
      due = @fee ? row.expires_at : Time.iso8601(row.snapshot.fetch("payment_deadline"))
      next if @number.nil? && due&.future?
      verify_original!(row, due)
      if self.class.unsubmitted?(row)
        if due <= Time.current
          receiver = @fee ? MembershipFees::Payment.new(row, account) : PassSales::Payment.new(row)
          receiver.close_unsubmitted!
        end
        next
      end
      raise Payments::InvalidResult unless @number && data["prepay_attempted"] == true && data["prepay_attempt"].present? &&
        data["prepay_outcome"].in?(%w[accepted unknown in_flight in_flight_order_found])
      next :query if due.future? && !data["closing"]
      row.update!(payment: data.merge("closing" => true)) unless data["closing"]
      :close
    end
  end

  def verify_original!(row, due)
    raise Payments::InvalidResult unless due && due > row.created_at && row.app_id && row.payable.is_a?(Integer) &&
      row.payable.positive? && row.paid.nil? && row.paid_at.nil? && row.refund_status == "none" && row.refunded.zero?
    identity = @fee ? fee_owner!(row) : pass_owner!(row, due)
    return unless @number

    other = @fee ? PassPurchase : MembershipRecord
    data = row.payment
    unless Payments::NUMBER.match?(@number) && !Order.exists?(payment_no: @number) && !other.exists?(payment_no: @number) &&
        data["channel"] == "wechat" && data["version"].in?(%w[v2 v3]) && data["mch_id"].present? &&
        data["config_ref"].is_a?(String) && data["config_ref"].match?(/\A[0-9a-f]{64}\z/) &&
        data["app_id"] == row.app_id && data["appid"] == row.app.appid && data["identity_id"] == identity &&
        identity.is_a?(Integer) && identity.positive? && data["payer_id"].present?
      raise Payments::InvalidResult
    end
  end

  def fee_owner!(row)
    event = MembershipEvent.find_by(user_id: row.user_id, number: row.number, action: "confirm")
    offer = row.data.except("previous", "appid", "covered")
    raise Payments::InvalidResult unless row.state == (@number ? "paying" : "created") && row.data["covered"] == false &&
      row.data["appid"] == row.app.appid && row.cents == offer.fetch("due") && event && row.fee["confirmation"].present? &&
      Time.iso8601(row.fee.fetch("confirmed_at")) == row.created_at && event.details["before"] == row.data["previous"] &&
      event.details["input"].eql?({ "offer" => offer, "appid" => row.app.appid })
    row.fee.fetch("identity_id")
  end

  def pass_owner!(row, due)
    terms = row.snapshot
    events = row.marketing_events.where(kind: "plan", user_id: row.user_id, app_id: row.app_id)
    reserve = events.find_by(action: "reserve", number: row.number)
    raise Payments::InvalidResult unless reserve && reserve.facts["deadline"] == due.as_json &&
      reserve.facts["expected"].eql?(terms.except("hold_id", "payment_deadline")) &&
      reserve.facts.values_at("offer", "version", "coupon").eql?([ row.marketing_offer_id, terms["version"], terms["coupon_id"] ]) &&
      terms.fetch("price") - terms.fetch("discount", 0) - terms.fetch("offset", 0) == row.payable && !row.pass_card
    intent = events.find_by(action: "purchase")
    if intent
      raise Payments::InvalidResult unless intent.result["snapshot"] == Appointments::Checkout.fingerprint(terms.to_json)
    end
    if terms["coupon_id"]
      coupon = Coupon.lock.find_by(id: terms["coupon_id"], user_id: row.user_id, state: "held", order_number: row.number)
      held = coupon&.marketing_events&.find_by(kind: "coupon", action: "hold", user_id: row.user_id, number: row.number)
      raise Payments::InvalidResult unless held && held.facts == { "id" => coupon.id, "lines" => [ { "plan" => row.marketing_offer_id, "cents" => terms["price"] } ] }
    end
    if terms["hold_id"]
      raise Payments::InvalidResult unless Points::Book.read(row.user).holds.key?(terms["hold_id"]) &&
        PointOperation.exists?(id: terms["hold_id"], user_id: row.user_id, source: "pass",
        appid: row.app.appid, number: row.number, kind: "hold", operation_key: "card.#{row.number}", deadline: due, amount: terms["points"])
    elsif terms.fetch("points", 0).positive?
      raise Payments::InvalidResult
    end
    # A current login is not the source of ownership for historical funds.
    # A legacy order without a purchase event still needs a matching binding.
    return intent.result.fetch("identity_id") if intent
    return unless @number
    identity = row.payment["identity_id"]
    raise Payments::InvalidResult unless UserApp.for_app(row.app).exists?(id: identity, user_id: row.user_id, openid: row.payment["payer_id"])
    identity
  end
end
