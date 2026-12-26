class Withdrawal < ApplicationRecord
  STATES = { 0 => "待审核", 1 => "待打款", 5 => "打款中", 2 => "已打款", 3 => "已驳回", 4 => "打款失败", 6 => "已撤回" }.freeze
  TRANSITIONS = { 0 => [ 1, 3, 6 ], 1 => [ 5 ], 5 => [ 2, 4 ] }.freeze
  HANDLING = {
    "withdrawal.approve" => "通过提现审核", "withdrawal.reject" => "驳回提现申请",
    "withdrawal.start" => "标记打款中", "withdrawal.paid" => "登记打款成功", "withdrawal.failed" => "登记打款失败",
    "withdrawal.verify" => "核验提现收款信息", "withdrawal.view" => "查看打款凭证", "withdrawal.download" => "下载打款凭证"
  }.freeze
  ACTIONS = { "withdrawal.request" => "本人申请提现", "withdrawal.cancel" => "本人撤回提现" }.freeze

  belongs_to :user
  belongs_to :app
  belongs_to :reviewer, class_name: "Admin", optional: true
  belongs_to :handler, class_name: "Admin", optional: true
  has_many_attached :transfer_proofs
  has_many :funds, dependent: :restrict_with_exception
  attr_readonly :user_id, :app_id, :withdrawal_no, :amount, :fee, :request_key, :created_at
  self.filter_attributes += [ :details, :request_key, :transfer_no, :proof_digest ]

  validate :preserve_history, on: :update

  def pending? = status == 0
  def withdrawn? = status == 6
  def payable? = status == 1
  def processing? = status == 5
  def paid? = status == 2
  def released? = status.in?([ 3, 4, 6 ])
  def channel = details.dig("account", "channel")
  def net = amount - fee

  def self.check_funds!(user)
    rows = where(user_id: user.id)
    wrong = rows.joins(<<~SQL)
      LEFT JOIN funds held ON held.withdrawal_id = withdrawals.id AND held.kind = 2
      LEFT JOIN funds paid ON paid.withdrawal_id = withdrawals.id AND paid.kind = 4
      LEFT JOIN funds released ON released.withdrawal_id = withdrawals.id AND released.kind = 3
    SQL
    if wrong.where(<<~SQL).exists?
      held.id IS NULL OR held.frozen_change <> withdrawals.amount OR
      (withdrawals.status IN (0,1,5) AND (released.id IS NOT NULL OR paid.id IS NOT NULL)) OR
      (withdrawals.status IN (3,4,6) AND (released.id IS NULL OR released.amount <> withdrawals.amount OR released.id < held.id)) OR
      (withdrawals.status = 2 AND (paid.id IS NULL OR paid.frozen_change <> -withdrawals.amount OR paid.id < held.id))
    SQL
      raise Catalog::Error, "请核实提现申请和冻结流水"
    end
  end

  def self.cipher
    key = Rails.application.key_generator.generate_key("withdrawal account v1", 32)
    ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
  end

  def seal!(values)
    details["account"]["encrypted_ref"] = self.class.cipher.encrypt_and_sign(values, purpose: context)
  end

  def matches?(values) = destination == values

  def masked_account
    self.class.mask(destination.fetch("account"))
  end

  def self.mask(value)
    value.length > 4 ? "•••• #{value.last(4)}" : "••••"
  end

  # Use a stable keyed index for uniqueness. Neither the uniqueness
  # query nor its SQL bind log receives the clear-text transfer reference.
  def self.transfer_index(reference)
    key = Rails.application.key_generator.generate_key("withdrawal transfer number v1")
    OpenSSL::HMAC.hexdigest("SHA256", key, reference)
  end

  def seal_reference!(reference)
    self.transfer_no = self.class.transfer_index(reference)
    details["transfer_ref"] = self.class.cipher.encrypt_and_sign(reference, purpose: [ withdrawal_no, transfer_no ].to_json)
  end

  def transfer_reference
    reference = self.class.cipher.decrypt_and_verify(details["transfer_ref"], purpose: [ withdrawal_no, transfer_no ].to_json)
    return reference if reference.is_a?(String) && self.class.transfer_index(reference) == transfer_no
    raise Catalog::Error, "转账凭证号待核实"
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, TypeError
    raise Catalog::Error, "转账凭证号待核实", cause: nil
  end

  def reason
    return unless details["reason"]
    note = self.class.cipher.decrypt_and_verify(details["reason"], purpose: [ withdrawal_no, status, "reason" ].to_json)
    raise Catalog::Error, "处理原因待核实" unless note.is_a?(String) && note.present?
    note
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    raise Catalog::Error, "处理原因待核实", cause: nil
  end

  def verified_destination
    values = destination
    required = details.fetch("rules").fetch("required")
    unless required.is_a?(Array) && required.include?("account") && (required - Withdrawals::Rules.fields(channel).keys).empty? &&
        required.all? { |key| values[key].is_a?(String) && values[key].present? }
      raise Catalog::Error, "申请时的收款资料待核实"
    end
    values.slice(*required)
  end

  def summary
    { number: withdrawal_no, status: STATES.fetch(status), amount: amount, fee: (released? ? 0 : fee),
      net: (net unless released?), channel: channel, reason: reason, paid_at: paid_at,
      account: masked_account, created_at: created_at, withdrawn_at: details["withdrawn_at"] }
  end

  private

  def preserve_history
    original = details_in_database
    valid = TRANSITIONS.fetch(status_in_database, []).include?(status) && details.slice(*original.keys) == original
    valid &&= !will_save_change_to_reviewer_id? && !will_save_change_to_reviewed_at? if reviewer_id_in_database
    valid &&= !will_save_change_to_handler_id? && !will_save_change_to_started_at? if handler_id_in_database
    errors.add(:base, "请按原申请状态和经办记录办理") unless valid
  end

  def context
    [ user_id, app_id, withdrawal_no, amount, fee, request_key, channel, details["identity_id"], details["rules"].sort ].to_json
  end

  def destination
    value = self.class.cipher.decrypt_and_verify(details.dig("account", "encrypted_ref"), purpose: context)
    return value if value.is_a?(Hash) && value["account"].is_a?(String) && value["account"].present?
    raise Catalog::Error, "收款凭据待核实"
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, ArgumentError, TypeError
    raise Catalog::Error, "收款凭据待核实", cause: nil
  end
end
