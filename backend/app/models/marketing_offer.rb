class MarketingOffer < ApplicationRecord
  belongs_to :category, optional: true
  has_many :coupons
  has_many :pass_purchases
  validates :name, presence: true, length: { maximum: 80 }
  validates :kind, inclusion: { in: %w[coupon plan] }
  validates :stock, :per_user, numericality: { only_integer: true, in: 1..2_147_483_647 }, allow_nil: true, if: -> { kind == "coupon" }
  validates :stock, numericality: { only_integer: true, in: 0..2_147_483_647 }, allow_nil: true, if: -> { kind == "plan" }
  validates :per_user, numericality: { only_integer: true, in: 1..2_147_483_647 }, allow_nil: true, if: -> { kind == "plan" }
  attr_readonly :kind
  before_destroy { throw :abort }

  def allocations
    kind == "coupon" ? coupons.where(replacement_for_id: nil) : pass_purchases.where.not(state: %w[closed refunded])
  end

  def check_capacity!(user)
    raise Marketing::Error, "已停用" unless enabled?
    raise Marketing::Error, "库存不足" if stock && allocations.count >= stock
    return unless per_user

    owners = kind == "plan" ? [ user.id, *AccountHandover.ancestors_of(user.id) ] : [ user.id ]
    raise Marketing::Error, "已达每人上限" if allocations.where(user_id: owners).count >= per_user
  end

  def snapshot
    terms.except("inactive").merge("name" => name, "version" => lock_version, "stock" => stock, "per_user" => per_user)
  end
end
