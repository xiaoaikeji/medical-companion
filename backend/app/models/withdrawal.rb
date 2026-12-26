class Withdrawal < ApplicationRecord
  STATES = { 0 => "待审核", 6 => "已撤回" }.freeze
  ACTIONS = { "withdrawal.request" => "本人申请提现", "withdrawal.cancel" => "本人撤回提现" }.freeze

  belongs_to :user
  belongs_to :app
  has_many :funds, dependent: :restrict_with_exception
  attr_readonly :user_id, :app_id, :withdrawal_no, :amount, :fee, :request_key, :created_at
  self.filter_attributes += [ :details, :request_key ]

  validate :withdrawal_only, on: :update

  def pending? = status == 0
  def withdrawn? = status == 6
  def channel = details.dig("account", "channel")
  def net = amount - fee

  def self.check_funds!(user)
    rows = where(user_id: user.id)
    wrong = rows.joins(<<~SQL)
      LEFT JOIN funds held ON held.withdrawal_id = withdrawals.id AND held.kind = 2
      LEFT JOIN funds released ON released.withdrawal_id = withdrawals.id AND released.kind = 3
    SQL
    if wrong.where(<<~SQL).exists?
      held.id IS NULL OR held.frozen_change <> withdrawals.amount OR
      (withdrawals.status = 0 AND released.id IS NOT NULL) OR
      (withdrawals.status = 6 AND (released.id IS NULL OR released.amount <> withdrawals.amount OR released.id < held.id))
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

  def summary
    { number: withdrawal_no, status: STATES.fetch(status), amount: amount, fee: (withdrawn? ? 0 : fee),
      net: (net if pending?), channel: channel,
      account: masked_account, created_at: created_at, withdrawn_at: details["withdrawn_at"] }
  end

  private

  def withdrawal_only
    unless status_in_database == 0 && withdrawn? && details.except("withdrawn_at") == details_in_database && details["withdrawn_at"].present?
      errors.add(:base, "只能撤回待审核的原申请")
    end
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
