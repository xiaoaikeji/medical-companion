# Terminal evidence only. The single current request remains in login_profile.
class AccountClosure < ApplicationRecord
  class Changed < StandardError; end
  class Unverified < StandardError; end

  belongs_to :user
  belongs_to :user_app
  self.filter_attributes += %i[coupon_ids]

  def readonly? = persisted?

  def matches?(account)
    request = account.login_profile["cancellation_request"]
    account.id == user_id && account.status == "cancelled" && request.is_a?(Hash) &&
      request["no"] == number && request["status"] == "done" && request["requested_at"] == created_at.utc.iso8601(6)
  end
end
