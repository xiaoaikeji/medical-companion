require "test_helper"
require_relative "../support/mini_program_account_lifecycle"

class MiniProgramAccountClosureSubscriptionsTest < ActionDispatch::IntegrationTest
  include MiniProgramAccountLifecycle

  test "the owner's signed once, long, declined and revoked histories can be cleared without a live channel" do
    record_subscription!
    record_subscription!(template: "ongoing", kind: "long")
    record_subscription!(template: "declined", kind: "long", decision: "decline")
    record_subscription!(template: "stopped")
    record_subscription!(template: "stopped", decision: "revoke")
    templates = subscriptions.fetch(@identity.id.to_s)
    assert_equal 1, templates["work"]["remaining"]
    assert templates["ongoing"]["active"]
    refute templates["declined"]["active"]
    assert_equal 0, templates["stopped"]["remaining"]
    assert_equal 2, templates["stopped"]["grants"].size
    view = intent
    assert_equal "confirm", view["next_step"]
    refute_includes response.body, templates["work"]["grants"].sole
    assert_equal "cancelled", confirm_exit(decision(view))["status"]
    assert_not @account.reload.login_profile.key?("subscriptions")
    assert_empty @identity.reload.sessions
    assert_empty Log.where(action: "account.cancelled", actor_id: @account.id).sole.details
  end

  test "a reserved one-off counts as held even when the receipt is still present" do
    ledger = record_subscription!
    key = ledger.available(@account.created_at..Time.current)
    # Exercise the ledger's signed reservation, without enqueuing a delivery.
    ledger.reserve!(key, Notification.new(id: 701))
    held = subscriptions
    assert_equal 0, held.dig(@identity.id.to_s, "work", "remaining")
    view = intent
    assert_equal "confirm", view["next_step"]
    set_subscription(held.dig(@identity.id.to_s, "work").merge("remaining" => 1))
    assert_retained
    store_subscriptions(held)
    assert_equal "cancelled", confirm_exit(decision(intent))["status"]
  end

  test "two authorizations cannot both be reserved by the same notification" do
    record_subscription!
    ledger = record_subscription!
    notice = Notification.new(id: 702)
    2.times { ledger.reserve!(ledger.available(@account.created_at..Time.current), notice) }
    assert_equal 0, subscriptions.dig(@identity.id.to_s, "work", "remaining")
    assert_retained
  end

  test "a receipt cannot move between owners, bindings or templates even when counters agree" do
    other = User.create!(platform: "wechat")
    outsider = UserApp.create!(app: @entry, user: other, openid: SecureRandom.hex)
    record_subscription!(identity: outsider)
    original = other.reload.attributes.deep_dup
    foreign = other.login_profile.fetch("subscriptions")
    store_subscriptions(foreign)
    assert_retained
    set_subscription(foreign.dig(outsider.id.to_s, "work"))
    assert_retained
    assert original == other.reload.attributes

    peer = App.create!(provider: "wechat", appid: "exit_peer", status: "active")
    sibling = UserApp.create!(app: peer, user: @account, openid: SecureRandom.hex)
    store_subscriptions({})
    record_subscription!(identity: sibling)
    record_subscription!
    valid = subscriptions
    assert_equal "confirm", intent["next_step"]
    store_subscriptions(valid.merge(sibling.id.to_s => valid.fetch(@identity.id.to_s)))
    assert_retained
    set_subscription(valid.dig(@identity.id.to_s, "work"), template: "other")
    assert_retained
  end

  test "unknown or inconsistent legacy material is retained including the old unsigned test fixtures" do
    [ { "active" => true, "remaining" => 1, "grants" => [ "grant" ] },
      { "active" => false, "remaining" => 2, "grants" => [ "issued" ] },
      { "active" => true, "remaining" => 3, "grants" => [ "once" ] },
      { "active" => false, "remaining" => 1, "grants" => [ "unverified" ] },
      { "active" => false, "remaining" => 0, "grants" => [] }, nil, [] ].each do |row|
      set_subscription(row)
      assert_retained
    end
    store_subscriptions({})
    assert_equal "confirm", intent["next_step"]
    record_subscription!(decision: "unknown")
    assert_retained
  end

  test "a receipt dated after the closure check is not verifiable yet" do
    travel 1.hour do
      record_subscription!
    end
    assert_retained
  end

  test "damaged, mixed and duplicate receipts or inconsistent counters never authorize a waiver" do
    grant(37)
    ticket = coupon
    record_subscription!
    record_subscription!(template: "other", kind: "long")
    valid = subscriptions.fetch(@identity.id.to_s)
    row = valid.fetch("work")
    stamp = row.fetch("grants").sole
    long = valid.fetch("other")
    input = decision(intent)
    [ { "remaining" => 2 }, { "remaining" => 0 }, { "remaining" => -1 }, { "remaining" => 1.0 },
      { "active" => true }, { "extra" => true }, { "grants" => [ "" ] }, { "grants" => [ nil ] },
      { "grants" => [ stamp.chop ] }, { "grants" => [ stamp, stamp ], "remaining" => 2 },
      { "grants" => [ stamp, long.fetch("grants").sole ], "remaining" => 2 } ].each do |change|
      set_subscription(row.merge(change))
      assert_retained
      assert_equal "cancellation_changed", confirm_exit(input, status: :conflict)["code"]
    end
    set_subscription(long.merge("active" => false), template: "other")
    assert_retained
    set_subscription(row, template: " ")
    assert_retained
    assert_empty @exchanges
    assert_equal 37, @account.reload.points
    assert_equal "available", ticket.reload.state
  end

  test "a verified revocation forbids a positive balance or an active long subscription" do
    record_subscription!(decision: "revoke")
    record_subscription!(template: "long", kind: "long", decision: "revoke")
    valid = subscriptions.fetch(@identity.id.to_s)
    assert_equal "confirm", intent["next_step"]
    set_subscription(valid["work"].merge("remaining" => 1))
    assert_retained
    set_subscription(valid["long"].merge("active" => true), template: "long")
    assert_retained
  end

  %i[before_exchange during_exchange].each do |stage|
    test "a contradiction #{stage} invalidates prior consent and stays blocked on reread" do
      grant(26)
      ticket = coupon
      record_subscription!
      input = decision(intent)
      invalid = subscriptions
      invalid.fetch(@identity.id.to_s).fetch("work")["remaining"] = 2
      if stage == :before_exchange
        store_subscriptions(invalid)
      else
        @exchange = -> { store_subscriptions(invalid) }
      end
      assert_equal "cancellation_changed", confirm_exit(input, status: :conflict)["code"]
      @exchange = nil
      assert_equal (stage == :before_exchange ? 0 : 1), @exchanges.size
      assert subscriptions == invalid
      assert_retained
      assert_equal 26, @account.reload.points
      assert_equal "available", ticket.reload.state
      assert_not_empty @identity.reload.sessions
    end
  end

  test "a valid change during exchange requires new consent even at identical counters and timestamp" do
    record_subscription!(kind: "long")
    first = subscriptions
    record_subscription!(kind: "long")
    second = subscriptions
    store_subscriptions(first)
    timestamp = @account.updated_at
    input = decision(intent)
    @exchange = -> { store_subscriptions(second) }
    assert_equal "cancellation_changed", confirm_exit(input, status: :conflict)["code"]
    @exchange = nil
    assert_equal timestamp, @account.reload.updated_at
    assert subscriptions == second
    refute AccountClosure.exists?(user: @account)
    fresh = intent
    assert_equal "confirm", fresh["next_step"]
    refute_equal input[:confirmation], fresh.fetch("confirmation")
    assert_equal "cancelled", confirm_exit(decision(fresh))["status"]
  end

  private

  def subscriptions = @account.reload.login_profile.fetch("subscriptions").deep_dup

  def set_subscription(data, template: "work")
    store_subscriptions(@identity.id.to_s => { template => data })
  end

  # Reproduce stored anomalies without relying on updated_at to invalidate
  # the confirmation. Do not change the owner or the original session.
  def store_subscriptions(value)
    @account.reload.update_columns(login_profile: @account.login_profile.merge("subscriptions" => value))
  end

  def assert_retained
    original = @account.reload.attributes.deep_dup
    devices = @identity.reload.attributes.deep_dup
    view = intent
    assert_equal "support", view["next_step"]
    assert_nil view["confirmation"]
    refute view["requires_waiver"]
    assert_equal "active", @account.reload.status
    assert original == @account.attributes
    assert devices == @identity.reload.attributes
    refute AccountClosure.exists?(user: @account)
    refute PointOperation.exists?(user: @account, kind: "waive")
    refute Log.exists?(action: "account.cancelled", actor_id: @account.id)
  end
end
