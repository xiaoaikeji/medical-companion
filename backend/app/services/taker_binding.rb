class TakerBinding < TakerChange
  OCCUPIED = "该账号已有服务人员档案，请核实本人身份及原档案，不能覆盖绑定。"

  def self.find_account(access, number)
    return unless number.to_s.match?(/\A\d{8}\z/)

    columns = %i[id platform nickname user_no updated_at]
    columns += %i[mobile mobile_verified_at] if access.mobile?
    access.users.select(*columns).where(platform: "wechat", status: "active").find_by(user_no: number)
  end

  def confirmation(account)
    ticket(:bind, account.id, account.updated_at.iso8601(6))
  end

  def bind!(input)
    authorized_transaction do |admin, access|
      raise Conflict, "档案已绑定本人账号，不能再次绑定" if @record.user_id
      account = access.users.lock.find_by(id: Directory.id(input[:account_id]), platform: "wechat", status: "active")
      raise Conflict, STALE unless account && valid_ticket?(input[:token], :bind, account.id, account.updated_at.iso8601(6))
      raise Conflict, "请先核实本人身份" unless input[:verified] == "1"
      raise Conflict, OCCUPIED if Taker.live.exists?(user_id: account.id)

      @record.update!(user: account)
      Log.record!(actor: admin, category: "personnel", action: "taker.bind", target: @record,
        details: { user_id: account.id, verified: true })
    end
  rescue ActiveRecord::RecordNotUnique
    raise Conflict, OCCUPIED
  end
end
