module Withdrawals
  class Handling
    FROM = { "approve" => 0, "reject" => 0, "start" => 1, "paid" => 5, "failed" => 5 }.freeze

    def self.ticket(row, actor)
      Withdrawal.cipher.encrypt_and_sign([ actor.id, row.id, row.withdrawal_no, row.status, row.lock_version ],
        purpose: "withdrawal handling")
    end

    def initialize(admin, id)
      @admin, @id = admin, Directory.id(id)
    end

    def verify!(ticket)
      locked do
        status, version = authorize!(ticket)
        raise Patients::Denied unless [ 0, 5 ].include?(status)
        current!(status, version)
        check_bank_applicant!
        account = @row.verified_destination
        event = audit!("verify")
        stamp = Withdrawal.cipher.encrypt_and_sign([ ticket, event.id ], purpose: verification_purpose)
        { account: account, stamp: stamp }
      end
    end

    def proof!(id, mode)
      locked do
        raise Patients::Denied unless @access.handle_transfers? && @row.handler_id == @actor.id && mode.in?(%w[view download])
        data = TransferProof.read(@row, Directory.id(id))
        audit!(mode)
        data
      end
    end

    def call(input)
      @input = input
      @decision = input[:decision]
      raise Catalog::Error, "请选择已经核实的结果" unless FROM.key?(@decision)
      if @decision == "paid"
        # Decode and strip metadata outside financial locks. Recheck every
        # grant and term before linking the resulting private blob.
        @upload = locked { process(prepare: true) }
        return :replayed if @upload == :replayed
        @blob = @upload.create_blob!
      end
      locked { process }
    rescue ActiveRecord::RecordNotUnique
      raise Catalog::Error, "凭证号或图片已有记录，请核对原转账，不能再次转账"
    ensure
      @blob.purge if @blob && !@blob.attachments.exists?
    end

    private

    def locked
      Admins::UserAccess.with_order_handler(@admin) do |_, actor|
        @actor, @access = actor, Admins::UserAccess.new(actor)
        raise Patients::Denied unless @access.read_withdrawals?
        source = @access.withdrawals.find(@id)
        owner = source.user_id
        @bank_identity = if source.channel == "bank"
          # Match the session lock order. Never resolve through a taker's current binding.
          UserApp.for_app(source.app).lock("FOR SHARE").find_by(
            id: source.details["identity_id"], user_id: owner, status: "active")
        end
        @user = Appointments::Income.lock_accounts(owner, owner, order_ids: []).fetch(owner)
        @row = @access.withdrawals.where(user_id: owner).lock.find(@id)
        @wallet = Appointments::Income.new(nil, @user)
        @wallet.reconcile!
        yield
      end
    end

    def authorize!(ticket)
      data = Withdrawal.cipher.decrypt_and_verify(ticket, purpose: "withdrawal handling") if ticket.is_a?(String)
      unless data.is_a?(Array) && data.first(3) == [ @actor.id, @row.id, @row.withdrawal_no ]
        raise Patients::Denied
      end
      status, version = data.last(2)
      raise Patients::Denied unless status.zero? ? @access.review_withdrawals? : @access.handle_transfers?
      raise Patients::Denied if status == 5 && @row.handler_id != @actor.id
      [ status, version ]
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      raise Patients::Denied
    end

    def current!(status, version)
      return if @row.status == status && @row.lock_version == version
      raise Catalog::Error, "提现状态已变化，请刷新核实，勿重复转账"
    end

    def process(prepare: false)
      status, version = authorize!(@input[:ticket])
      raise Patients::Denied unless FROM.fetch(@decision) == status
      raise Catalog::Error, "请先核实并确认本次办理" unless @input[:checked] == "1"
      key = "operation_#{status}"
      fingerprint = request_digest
      return :replayed if @row.details[key] == fingerprint
      current!(status, version)
      check_bank_applicant! if @decision.in?(%w[approve start paid])
      account = @row.verified_destination
      verify_stamp! if @decision.in?(%w[approve paid])
      check_terms! if @decision.in?(%w[approve start])
      if @decision == "paid"
        check_payment!(account)
        return TransferProof.new(@input[:proof], @row, Withdrawal.transfer_index(@input[:transfer_no])) if prepare
      end

      @row.details[key] = fingerprint
      @row.assign_attributes(reviewer: @actor, reviewed_at: Time.current) if status.zero?
      case @decision
      when "approve"
        @row.update!(status: 1)
      when "start"
        @row.update!(status: 5, handler: @actor, started_at: Time.current)
      when "reject", "failed"
        release!(account)
        fund = @wallet.release!(@row)
      when "paid"
        attach!
        fund = @wallet.transfer!(@row)
      end
      audit!(@decision, before: status, after: @row.status, fund_id: fund&.id, net_cents: (@row.net if @row.paid?))
      :recorded
    end

    def check_bank_applicant!
      return unless @row.channel == "bank"
      unless @user.status == "active" && @bank_identity && @bank_identity.id == @row.details["identity_id"]
        raise Catalog::Error, "请核实原申请账号和身份"
      end
    end

    def check_terms!
      rules = @row.details.fetch("rules")
      day = @row.created_at.in_time_zone("Asia/Shanghai").all_day
      count = Withdrawal.where(user: @user, created_at: day, id: ..@row.id).count
      identity = @bank_identity || UserApp.for_app(@row.app).find_by(id: @row.details["identity_id"], user_id: @row.user_id)
      valid = @user.status == "active" && identity && rules["fee_cents"] == @row.fee &&
        rules["min_cents"].is_a?(Integer) && @row.amount >= rules["min_cents"] &&
        rules["daily_limit"].is_a?(Integer) && count.between?(1, rules["daily_limit"]) &&
        @user.frozen_balance >= @row.amount && @row.net.positive?
      raise Catalog::Error, "请核实原申请账号、当日申请次数、手续费及冻结款" unless valid
    end

    def verification_purpose
      return "withdrawal verification" unless @row.channel == "bank"

      # The reviewer must have seen this exact sealed destination.
      "withdrawal verification:#{Digest::SHA256.hexdigest(@row.details.dig('account', 'encrypted_ref'))}"
    end

    def verify_stamp!
      stamp = @input[:stamp]
      data = Withdrawal.cipher.decrypt_and_verify(stamp, purpose: verification_purpose) if stamp.is_a?(String)
      return if data.is_a?(Array) && data.first == @input[:ticket] &&
        Log.exists?(id: data.last, actor_id: @actor.id, actor_type: "Admin", target_type: "Withdrawal", target_id: @row.id,
          category: "withdrawal", status: "success", action: "withdrawal.verify")
      raise Catalog::Error, "请先查看并核对申请时确认的收款信息"
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      raise Patients::Denied
    end

    def check_payment!(account)
      unless @input[:recipient] == account["account"] && (!account["name"] || @input[:recipient_name] == account["name"])
        raise Catalog::Error, "实转收款人与原申请不符，请核对原凭证，勿再次转账"
      end
      amount = @input[:amount].to_s
      unless amount.match?(/\A\d{1,17}(?:\.\d{1,2})?\z/) && BigDecimal(amount) * 100 == @row.net
        raise Catalog::Error, "实转金额必须等于本单预计实到金额"
      end
      reference = @input[:transfer_no]
      unless reference.is_a?(String) && reference.present? && reference == reference.strip &&
          reference.length <= 255 && !reference.match?(/[[:cntrl:]]/) && !reference.include?(account.fetch("account"))
        raise Catalog::Error, "请填写原转账凭证号，勿填写收款账号"
      end
      if Withdrawal.exists?(transfer_no: Withdrawal.transfer_index(reference))
        raise Catalog::Error, "转账凭证号已有记录，请查原账，不能再次转账"
      end
    end

    def release!(account)
      reason = @input[:reason].to_s.strip
      if reason.blank? || reason.length > 300 || account.values_at("name", "account").compact.any? { |v| reason.include?(v) }
        raise Catalog::Error, "请写明处理原因，限 300 字，勿填姓名和收款账号"
      end
      if @decision == "failed" && (@input[:confirmed_failure] != "1" || reason.match?(/超时|未明|未知|不确定|待核实|无回执|处理中|没收到回执/))
        raise Catalog::Error, "结果未明请保留打款中，不能解冻或再转"
      end
      state = @decision == "reject" ? 3 : 4
      @row.details["reason"] = Withdrawal.cipher.encrypt_and_sign(reason, purpose: [ @row.withdrawal_no, state, "reason" ].to_json)
      @row.details["finished_at"] = Time.current.iso8601(6)
      @row.update!(status: state)
    end

    def attach!
      id = @row.transfer_proofs_attachments.create!(blob: @blob).id
      @row.details.merge!("proof_id" => id, "net_cents" => @row.net)
      @row.seal_reference!(@input[:transfer_no])
      @row.update!(status: 2, proof_digest: @upload.digest, paid_at: Time.current)
      TransferProof.read(@row, id)
    end

    def request_digest
      fields = @input.values_at(:decision, :reason, :recipient, :recipient_name, :amount, :transfer_no, :confirmed_failure)
      if @decision == "paid"
        proof = @input[:proof]
        MediaUpload.new(proof, as: :content_image).validate!
        fields << Digest::SHA256.file(proof.tempfile.path).hexdigest
      end
      OpenSSL::HMAC.hexdigest("SHA256", Rails.application.key_generator.generate_key("withdrawal retries"),
        [ @actor.id, @row.id, fields ].to_json)
    end

    def audit!(action, **facts)
      event = Log.record!(category: "withdrawal", source: "admin", action: "withdrawal.#{action}", actor: @actor, target: @row,
        details: { number: @row.withdrawal_no, app_id: @row.app_id, amount_cents: @row.amount }.merge(facts.compact))
      Notice.enqueue(event)
      event
    end
  end
end
