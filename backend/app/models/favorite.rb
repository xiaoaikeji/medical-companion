class Favorite < ApplicationRecord
  belongs_to :user
  belongs_to :taker, optional: true
  belongs_to :service, optional: true
  attr_readonly :user_id, :taker_id, :service_id

  validate do
    errors.add(:base, "请只选择一个收藏对象") unless [ taker_id, service_id ].compact.one?
  end
end
