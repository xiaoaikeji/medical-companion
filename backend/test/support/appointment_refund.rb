module AppointmentRefund
  def received(row)
    identity = UserApp.for_app(@apps.first).find_by!(user: @buyer)
    row.update!(payment_no: Payments.generate_number, payment: { channel: "wechat", version: "v3", config_ref: SecureRandom.hex(32),
      mch_id: "900000024", appid: identity.appid, app_id: @apps.first.id, identity_id: identity.id, payer_id: identity.openid, prepay_attempted: true })
    Appointments::PaymentReceiver.locked(Order.where(id: row.id)) do |order|
      Appointments::PaymentReceiver.new(order).apply!(kind: :payment, state: "SUCCESS", paid_at: Time.current.floor,
        paid_cents: row.payable, transaction_id: "4200#{SecureRandom.random_number(10**18)}")
    end
    row.reload
  end
end
