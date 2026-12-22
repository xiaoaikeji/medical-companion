require "test_helper"
require_relative "../support/marketing_setup"

class MarketingRaceTest < ActiveSupport::TestCase
  include MarketingSetup
  self.use_transactional_tests = false

  test "last coupon and last pass stock survive competing users on different connections" do
    setup_marketing
    @offers = [ offer("coupon", stock: "1"), offer("plan", stock: "1") ]
    race { |u| issue(@offers.first, "claim#{u.id}", user: u) }
    race { |u| reserve(@offers.last, "card#{u.id}", user: u) }
    assert_equal 1, @offers.first.coupons.count
    assert_equal 1, @offers.last.pass_purchases.count

    purchase = @offers.last.pass_purchases.sole
    Marketing.plans = Module.new
    card = Marketing::Passes.settle!(purchase: purchase, outcome: "paid", cents: purchase.snapshot["price"], paid_at: Time.current)
    race("本组可用次数不足") do |u|
      Marketing::Passes.hold!(card: card, user: purchase.user, number: "last#{u.id}", bucket: "单项", item: "P3")
    end
    assert_equal 0, card.reload.remaining["单项"]
    assert_equal 1, card.pass_entries.count
  ensure
    ids = [ @user.id, @other.id ]
    MarketingEvent.where(user_id: ids).delete_all
    Coupon.where(user_id: ids).delete_all
    PassEntry.where(user_id: ids).delete_all
    PassCard.where(holder_id: ids).delete_all
    PassPurchase.where(user_id: ids).delete_all
    Log.where(actor_type: "Admin", actor_id: @actor.id).delete_all
    MarketingOffer.where(id: @offers).delete_all
    Category.where(id: [ @root, @category, @plan_category ]).delete_all
    UserApp.where(user_id: ids).delete_all
    User.where(id: ids).delete_all
    App.where(id: @origin_app.id).delete_all
    Admin.where(id: @actor.id).delete_all
    restore_marketing
  end

  private

  def race(rejected = "库存不足")
    ready = Queue.new
    go = Queue.new
    workers = [ @user, @other ].map do |user|
      Thread.new do
        User.connection_pool.with_connection do
          ready << true
          go.pop
          yield user
          :ok
        rescue Marketing::Error => e
          e.message
        end
      end
    end
    2.times { ready.pop }
    2.times { go << true }
    assert_equal [ :ok, rejected ].sort_by(&:to_s), workers.map(&:value).sort_by(&:to_s)
  end
end
