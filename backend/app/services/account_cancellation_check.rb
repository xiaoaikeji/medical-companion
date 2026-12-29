# Read under the authenticated account lock. This inventory can never authorize
# an exit, a waiver, a change of binding or the creation of a new account.
class AccountCancellationCheck
  include Orders
  include Benefits
  include Funds

  MAX = 2**53 - 1
  LEVELS = %w[review pending needs_waiver].freeze
  class Uncertain < StandardError; end

  def initialize(user)
    @user = user
    @now = Time.current.floor(6)
    @issues = {}
  end

  def progress
    base = { account_status: @user.status, request_status: "none", number: nil, requested_at: nil,
      reason_code: nil, can_submit: false }
    return base unless @user.login_profile.key?("cancellation_request")

    unknown = base.merge(request_status: "unknown", reason_code: "unknown")
    request = @user.login_profile["cancellation_request"]
    return unknown unless request.is_a?(Hash)
    status, number, time = request.values_at("status", "no", "requested_at")
    return unknown unless %w[pending review rejected done].include?(status) && number.is_a?(String) &&
      BusinessNumber::FORMAT.match?(number) && time.is_a?(String) && time.match?(/(?:Z|[+-]\d{2}:\d{2})\z/)
    requested = Time.iso8601(time)
    # Time.iso8601 can roll an impossible day into the next month.
    return unknown if requested > @now || !time.start_with?(requested.strftime("%Y-%m-%dT%H:%M:%S"))

    # The request's status is not the user's status. Never return an internal note.
    base.merge(request_status: status, number: number, requested_at: requested.utc.iso8601(3),
      reason_code: status == "done" ? "status_mismatch" : status)
  rescue ArgumentError
    unknown
  end

  def summary
    current = progress
    case current[:request_status]
    when "pending" then issue(:request_pending)
    when "review" then issue(:request_review, :review)
    when "unknown", "done" then issue(:request_unknown, :review)
    end
    inspect_group(:unknown) { check_legacy_storage }
    inspect_group(:order_review) { buyer_orders }
    inspect_group(:order_review) { staff_orders }
    benefits = benefit_summary
    funds = fund_summary
    list = @issues.values.sort_by { |item| [ LEVELS.index(item[:level]), item[:code] ] }
    { progress: current, screen: list.first&.fetch(:level) || "none_seen", issues: list, benefits: benefits, funds: funds }
  end

  private

  def issue(code, level = :pending, count: 1, number: nil)
    return if count.zero?
    item = @issues[code] ||= { code: code.to_s, level: level.to_s, count: 0, numbers: [] }
    item[:count] += count
    if number && item[:numbers].size < 20 && !item[:numbers].include?(number)
      raise Uncertain unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)
      item[:numbers] << number
    end
  end

  def check_legacy_storage
    subscriptions = @user.login_profile.fetch("subscriptions", {})
    raise Uncertain unless subscriptions.is_a?(Hash)
    # A legacy nested device/authorization structure must be reconciled, not pruned.
    mixed = UserApp.where(user_id: @user.id).where(<<~SQL).exists?
      EXISTS (SELECT 1 FROM jsonb_each(user_apps.sessions) s WHERE jsonb_typeof(s.value) <> 'number')
    SQL
    raise Uncertain if mixed
  end

  def amount!(value)
    raise Uncertain unless value.is_a?(Integer) && value.between?(0, MAX)
    value
  end

  def inspect_group(code)
    yield
  rescue Uncertain, Catalog::Error, Marketing::Error, Points::Error, Memberships::Error, Payments::Error,
      KeyError, ArgumentError, TypeError, RangeError, ActiveSupport::MessageEncryptor::InvalidMessage
    issue(code, :review)
    nil
  end
end
