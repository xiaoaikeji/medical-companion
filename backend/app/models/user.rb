class User < ApplicationRecord
  include BusinessReferences
  attr_readonly :balance, :frozen_balance
  validate :empty_wallet, on: :create
  protect_business_reference("已有服务佣金或余额记录") do |user|
    User.where(id: user.id).where("balance <> 0 OR frozen_balance <> 0").exists? ||
      Fund.exists?(user_id: user.id) ||
      Order.where(status: "cancelled").where("details#>>'{cancellation,taker_user_id}' = ?", user.id.to_s).exists? ||
      Order.where(status: "completed").where("details->>'commission_payee_id' = ?", user.id.to_s).exists?
  end
  protect_business_reference("已有预约订单") { |user| Order.exists?(user_id: user.id) }
  protect_business_reference("已有收藏") { |user| Favorite.exists?(user_id: user.id) }
  protect_business_reference("已有家庭档案") { |user| Patient.exists?(user_id: user.id) }
  protect_business_reference("已有服务人员档案") { |user| Taker.exists?(user_id: user.id) }
  protect_business_reference("已有营销权益或历史记录") do |user|
    MarketingEvent.exists?(user_id: user.id) || Coupon.exists?(user_id: user.id) ||
      PassPurchase.exists?(user_id: user.id) || PassCard.exists?(holder_id: user.id) || PassEntry.exists?(user_id: user.id)
  end
  has_many :point_entries
  protect_business_reference("已有会员记录") do |user|
    MembershipEvent.exists?(user_id: user.id) || MembershipRecord.exists?(user_id: user.id)
  end
  protect_business_reference("已有积分历史") { |user| PointOperation.exists?(user_id: user.id) }

  protect_business_reference("已有注销或账号交接记录") do |user|
    User.where(id: user.id).where("status = 'cancelled' OR login_profile ? 'cancellation_request'").exists? ||
      AccountClosure.exists?(user_id: user.id) || AccountHandover.exists?(to_user_id: user.id)
  end
  before_destroy :protect_business_history, prepend: true
  has_many :user_apps, dependent: :restrict_with_error
  has_one_attached :avatar
  attr_readonly :platform, :user_no
  validates :platform, inclusion: { in: App::PROVIDERS.keys }
  before_validation :generate_user_number, on: :create
  validate :protect_terminal_account
  before_update :invalidate_previous_sessions, if: -> { will_save_change_to_status?(from: "disabled", to: "active") }

  def display_name
    nickname.presence || "#{App::PROVIDERS[platform]}用户#{id}"
  end

  def avatar_initial
    display_name.each_grapheme_cluster.first
  end

  def self.matching_identity(query, verified_mobile: false)
    term = "%#{sanitize_sql_like(query)}%"
    matches = where("users.nickname ILIKE :term OR users.user_no LIKE :term", term: term)
    if verified_mobile
      matches = matches.or(where.not(mobile_verified_at: nil).where("users.mobile LIKE ?", term))
    end
    App::PROVIDERS.each do |platform, label|
      unnamed = where(platform: platform).where("NULLIF(BTRIM(users.nickname), '') IS NULL")
      matches = matches.or(unnamed.where("(? || users.id::text) ILIKE ?", "#{label}用户", term))
    end
    matches
  end

  def verified_mobile
    mobile if mobile_verified_at?
  end

  # Both identity audit and locked merging consult this guard.
  def business_history? = business_reference_reason.present?

  def notification_deliverable?(event, generation: 0)
    !User.exists?(id: id, status: "cancelled") &&
      (event != "phone_authorized" || Notifications::GroupNotice.deliverable?(event, generation: generation))
  end

  def verify_mobile!(number)
    update!(mobile: number, mobile_verified_at: Time.current)
  end

  def account_profile
    profile = slice(:user_no, :nickname, :avatar_url).merge(login_profile.slice("device_model", "operating_system", "region"))
    profile[:display_name] = display_name
    profile[:avatar_initial] = avatar_initial
    profile[:mobile] = verified_mobile if verified_mobile.present?
    profile
  end

  private

  # Closure uses a conditional, locked write in its dedicated transaction.
  # A stale admin or background record must not reopen or refill that account.
  def protect_terminal_account
    if (will_save_change_to_status? && status == "cancelled") ||
        (persisted? && has_changes_to_save? && User.where(id: id).lock("FOR NO KEY UPDATE").pick(:status) == "cancelled")
      errors.add(:base, "已注销账号不能直接修改")
    end
  end

  def empty_wallet
    errors.add(:base, "新账号余额应为零") unless balance == 0 && frozen_balance == 0
  end

  def protect_business_history
    lock! if persisted?
    return unless business_history?

    errors.add(:base, "已有业务引用记录，不能删除用户")
    throw :abort
  end

  def invalidate_previous_sessions
    self.session_version += 1
  end

  def generate_user_number
    self.user_no ||= SecureRandom.random_number(10_000_000..99_999_999).to_s
  end
end
