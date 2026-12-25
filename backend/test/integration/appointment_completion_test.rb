require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol].each do |file|
  require_relative "../support/#{file}"
end

require_relative "../support/appointment_service"

class AppointmentCompletionTest < ActionDispatch::IntegrationTest
  include AppointmentService
  Flow = Appointments::Completion

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
  end

  test "first submission revokes access, preserves check-in and admits only the buyer to confirmation" do
    refute Flow.respond_to?(:new)
    refute Appointments::CompletionEffects.respond_to?(:return_pass!)
    serving(cash: true)
    arrival = @row.fulfillment["submitted_at"]
    due = @at + 5.hours
    travel_to due
    old = current(@row)
    assert_raises(Patients::Denied) { Flow.submit!(@session, @row.id, **old) }
    assert_raises(Patients::Denied) { as_worker { Flow.submit!(@session, @row.id, **old.merge(attempt: "old")) } }
    submit_end
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    assert_equal "pending_completion", @row.status
    refute Appointments::PatientOrders.facts(@row).eligible
    assert_equal arrival, @row.fulfillment["submitted_at"]
    assert_equal due.iso8601(6), @row.fulfillment["ended_at"]
    assert_equal (due + 24.hours).iso8601(6), @row.fulfillment["completion_due_at"]
    assert_raises(Catalog::Error) { as_worker { Flow.submit!(@session, @row.id, **old) } }
    assert_raises(Patients::Denied) { Flow.confirm!(@c, @row.id, version: version) }
    assert_nil @row.completed_at
    assert_raises(Marketing::Pending) { PeizhenCheckout.complete!(user: @buyer, number: @row.order_no) }
    event = Log.find_by!(target_id: @row.id, action: "appointment.submitted")
    assert_equal :pending, AppointmentNoticeWorker.new.perform(event.id)
    travel_to due + 2.hours
    assert_equal :completed, confirm
    assert_equal Time.current, @row.reload.completed_at
    assert_nil AppointmentNoticeWorker.new.perform(event.id)
    assert_equal @worker.id, @row.details["commission_payee_id"]
    assert_equal 23840, @row.details.dig("commission", "cents")
    assert_equal 29800, @row.details.dig("benefits", "net")
    assert_equal (Time.current + 15.days).iso8601(6), @row.fulfillment["review_due_at"]
    assert_equal :closed, confirm
    refute @row.update(status: "cancelled", completed_at: nil)
    AppointmentCompletionWorker.new.perform
    assert_equal 1, MarketingEvent.where(number: @row.order_no, action: "complete").count
  end

  test "automatic completion respects the original deadline and linked cases, no restart after terminal" do
    serving
    travel_to @at + 5.hours
    submit_end
    @settings.update!(settings: @settings.settings.merge("complete_hours" => 1))
    travel 2.hours
    change_case("complaints", "a", "submitted_at")
    travel 1.hour
    change_case("risks", "b", "submitted_at")
    change_case("complaints", "a", "withdrawn_at")
    assert_equal 22.hours.to_i, @row.fulfillment["completion_remaining_seconds"]
    assert_nil @row.fulfillment["completion_due_at"]
    assert_equal :blocked, confirm
    travel 24.hours
    AppointmentCompletionWorker.new.perform
    assert_nil @row.reload.completed_at
    change_case("risks", "b", "closed_at")
    assert_equal (Time.current + 22.hours).iso8601(6), @row.fulfillment["completion_due_at"]
    travel 22.hours - 1.second
    AppointmentCompletionWorker.new.perform
    assert_nil @row.reload.completed_at
    travel 1.second
    2.times { AppointmentCompletionWorker.new.perform }
    assert_equal Time.current, @row.reload.completed_at
    assert_equal 0, @row.details.dig("benefits", "net")
    refute MembershipRecord.exists?(number: @row.order_no)
    assert_equal "auto_completed", @row.fulfillment["completion_method"]
    change_case("complaints", "c", "submitted_at")
    assert_equal "paused", @row.details.dig("commission", "status")
    change_case("complaints", "c", "closed_at")
    assert_nil @row.fulfillment["completion_due_at"]
  end

  test "required feedback is purpose bound, encrypted and separate from medical access" do
    @service.update!(rules: @service.rules.merge("feedback_required" => true))
    serving
    travel_to @at + 5.hours
    assert_raises(Catalog::Error) { submit_end(feedback: "  ") }
    assert_raises(Catalog::Error) { submit_end(feedback: "\u200b") }
    assert_raises(MediaUpload::Invalid) { submit_end(photos: [ fixture_file_upload("storage.png", "image/jpeg") ]) }
    submit_end(feedback: "不公开的反馈正文", photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ])
    refute_includes @row.details.to_json, "不公开的反馈正文"
    refute_includes Log.where(target_type: "Order", target_id: @row.id).pluck(:details).to_json, "不公开的反馈正文"
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    assert_equal [ "[FILTERED]" ] * 3, filter.filter(termination: { reason: "说明", commission: "20" },
      feedback: "反馈", evidence: "依据").values
    image = @row.feedback_photos_attachments.sole
    assert_equal "application/octet-stream", image.blob.content_type
    assert_raises(Patients::Denied) { Flow.feedback(@a, @row.id, version: version, photo: image.id) }
    klass = Appointments::FeedbackPhoto
    original = klass.method(:authorized?)
    begin
      klass.define_singleton_method(:authorized?) { |identity, row| identity.user_id == row.user_id }
      assert_equal "不公开的反馈正文", Flow.feedback(@a, @row.id, version: version)[:feedback]
      assert_equal "image/jpeg", Flow.feedback(@b, @row.id, version: version, photo: image.id).first
      assert_raises(Patients::Denied) { Flow.feedback(@c, @row.id, version: version) }
    ensure
      klass.define_singleton_method(:authorized?, original)
    end
    assert_raises(Patients::Denied) { Flow.feedback(@a, @row.id, version: version) }
  end

  test "early completion at agreed full price and one retained redemption" do
    @row = booked(card: pass_card)
    begin_service
    travel 2.hours
    assert_raises(Marketing::Pending) { PeizhenPlans.complete!(entry: PassEntry.find(@row.fulfillment["pass_entry_id"]), app: @apps.first) }
    assert_raises(Catalog::Error) { submit_end }
    Flow.agree_early!(@b, @row.id, version: version)
    submit_end
    assert_equal :completed, confirm
    assert_equal "redemption", @row.reload.details.dig("benefits", "state")
    assert_equal 0, MembershipRecord.find_by!(user: @buyer, kind: "redemption", number: "use.#{@row.fulfillment["pass_entry_id"]}").cents
    assert_equal 23840, @row.details.dig("commission", "cents")
    assert_equal "confirmed", PassEntry.find(@row.fulfillment["pass_entry_id"]).state
  end

  test "interrupted cash keeps service and commission, defers benefits to actual refund" do
    @service.update!(price: 25000, rules: @service.rules.merge("points" => { "reward" => 1 }))
    serving(cash: true)
    travel 2.hours
    interrupt
    assert_equal :blocked, confirm
    resolve("partial", refund: "125", commission: "120")
    assert_equal "提前结束，已处理", Flow.summary(@a, @row.id)[:label]
    assert_equal "completed", @row.reload.status
    assert_equal 0, @row.refunded
    assert_equal 12000, @row.details.dig("commission", "cents")
    assert_equal "paused", @row.details.dig("commission", "status")
    assert_equal "pending", @row.details.dig("benefits", "state")
    assert_raises(Catalog::Error) { resolve("not_started") }
    Marketing::Checkout.refund!(user: @buyer, number: @row.order_no, refund: "refund.1", outcome: "success",
      cents: 12500, responsibility: :platform)
    @row.update!(refunded: 12500, refund_status: "partial")
    2.times { AppointmentCompletionWorker.new.perform }
    assert_equal 12500, @row.reload.details.dig("benefits", "net")
    assert_equal 125, PointOperation.find(@row.details.dig("benefits", "grant")).amount
    assert_equal 12500, MembershipRecord.find_by!(user: @buyer, number: @row.order_no).cents
    assert_equal 1, MarketingEvent.where(number: @row.order_no, action: "complete").count
  end

  test "zero performance returns the exact pass once without erasing the service start" do
    @row = booked(card: pass_card)
    begin_service
    before = @row.fulfillment["started_at"]
    interrupt
    resolve("not_started")
    assert_equal "cancelled", @row.reload.status
    assert_equal before, @row.fulfillment["started_at"]
    assert_equal "returned", PassEntry.find(@row.fulfillment["pass_entry_id"]).state
    assert_nil @row.details["commission"]
    assert_raises(Catalog::Error) { resolve("not_started") }
  end

  test "paid and actually served segments are completed independently exactly once" do
    serving(cash: true)
    first = settle(reserve, setup: false)
    second = settle(reserve, setup: false)
    travel_to first.scheduled_at
    enter(first)
    travel 1.hour
    finish(first)
    enter(second)
    travel 1.hour
    submit_end
    assert_equal :completed, confirm
    [ first, second ].each do |row|
      assert_equal @row.reload.completed_at, row.reload.completed_at
      assert_equal 5000, row.details.dig("commission", "cents")
      assert_nil row.details["benefits"]
      refute MembershipRecord.exists?(number: row.order_no)
    end
    assert_equal 29800, @row.details.dig("benefits", "net")
  end

  test "pending payment retains only its slot through service end until closed" do
    serving
    pending = reserve
    travel_to pending.scheduled_at
    submit_end
    assert_equal :blocked, confirm
    assert_equal pending.scheduled_at, calendar[:start_at]
    Appointments::PaymentSweep.check!(pending.id)
    assert_equal "closed", pending.reload.payment_status
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    assert_equal :completed, confirm
  end

  test "submit and complete audit failures roll back attachments, clocks and all ledgers" do
    serving
    travel_to @at + 5.hours
    count = ActiveStorage::Blob.count
    fail_log("submitted") { submit_end(photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ]) }
    assert_equal count, ActiveStorage::Blob.count
    assert_equal "in_service", @row.reload.status
    submit_end
    fail_log("confirmed") { confirm }
    assert_nil @row.reload.completed_at
    assert_nil @row.details["commission"]
    assert_not MarketingEvent.exists?(action: "complete", number: @row.order_no)
    assert_equal :completed, confirm
  end

  test "unentered and partially used extensions need separate findings" do
    serving
    first = settle(reserve)
    second = settle(reserve, setup: false)
    travel_to first.scheduled_at
    enter(first)
    travel 12.minutes
    interrupt
    assert_raises(Catalog::Error) { resolve("partial", refund: "0", commission: "95") }
    review(second, "unused")
    review(first, "partial")
    assert_raises(Catalog::Error) { resolve("extra", segment: first.id, refund: "51", commission: "20") }
    resolve("extra", segment: first.id, refund: "35", commission: "20")
    resolve("partial", refund: "0", commission: "95")
    assert_equal "cancelled", second.reload.status
    assert_nil second.details["commission"]
    assert_equal 5000, second.details.dig("extra_review", "refund_due")
    assert_equal "completed", first.reload.status
    assert_equal 2000, first.details.dig("commission", "cents")
    assert_equal "paused", first.details.dig("commission", "status")
    assert_equal 9500, @row.reload.details.dig("commission", "cents")
  end

  test "partial pass reversal and zero performance are distinct from cash refunds" do
    @row = booked(card: pass_card)
    begin_service
    travel 2.hours
    interrupt
    sign_in @desk
    get admins_order_path(@row)
    assert_select "select[name='termination[pass]'][data-enhanced-select=single][required]"
    assert_raises(Catalog::Error) { resolve("partial", refund: "0", commission: "70") }
    fail_log("partial") { resolve("partial", refund: "0", commission: "70", pass: "return") }
    assert_equal "confirmed", PassEntry.find(@row.fulfillment["pass_entry_id"]).state
    resolve("partial", refund: "0", commission: "70", pass: "return")
    assert_equal "returned", PassEntry.find(@row.reload.fulfillment["pass_entry_id"]).state
    assert_equal "completed", @row.status
    assert_equal "returned", @row.details.dig("benefits", "state")
    assert_not MarketingEvent.exists?(action: "complete", number: @row.order_no)
  end

  test "authorized review uses original order, filters and version, denied after revocation" do
    serving(cash: true)
    sign_in @desk
    travel 1.hour
    context = { owner: @buyer.id, patient: @patient.id, completion: "interrupt", page: 2 }
    post termination_admins_order_path(@row, context), params: { version: version, termination: { decision: "interrupt",
      review_note: "双方确认现场无法继续", checks: %w[parties service] } }
    assert_redirected_to admins_order_path(@row, context.merge(anchor: "completion"))
    get admins_orders_path(completion: "interrupt")
    assert_select "td[data-label='履约状态'] .badge", text: "待用户确认完成"
    get admins_order_path(@row, context)
    assert_select "#completion .modal", count: 2
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { resolve("not_started") }
    assert_equal "pending_completion", @row.reload.status
  end

  test "refund request pauses manual and timed confirmation and a form draft has no effect" do
    serving
    travel_to @at + 5.hours
    submit_end
    @row.update!(details: @row.details.merge("refund" => { "items" => [ { "status" => "draft" } ] }))
    travel 2.hours
    assert_equal :waiting, Flow.recheck!(@row.id, automatic: true)
    @row.details["refund"]["items"][0].merge!("submitted_at" => Time.current.iso8601, "status" => "requested")
    @row.save!
    travel 1.hour
    assert_equal :blocked, confirm
    assert_equal 22.hours.to_i, @row.reload.fulfillment["completion_remaining_seconds"]
    @row.details["refund"]["items"][0]["status"] = "rejected"
    @row.save!
    assert_equal :completed, confirm
  end

  test "zero service cash remains pending while a zero cash coupon uses the original reversal" do
    serving
    interrupt
    assert_raises(Catalog::Error) { resolve("not_started") }
    resolve("not_started", responsibility: "platform")
    assert_equal "cancelled", @row.reload.status
    assert_equal false, @row.details.dig("unfulfilled", "benefits_pending")
    assert_equal 1, MarketingEvent.where(action: "refund", number: "undo.#{@row.order_no}").count
  end

  test "actual completion revokes a working document grant including prior links" do
    @service.update!(rules: @service.rules.merge("required_documents" => [ 2 ]))
    @row = booked
    Appointments::Materials.confirm!(@desk, @row.id, version: version, required: [ 2 ], to_view: [ 2 ])
    owner = Patients::OrderAccess.new(@b)
    owner.decide!(@row.id, type: 2, allow: true, ticket: owner.review(@row.id)[:ticket])
    begin_service
    travel_to @at + 5.hours
    worker = Patients::OrderAccess.new(@session)
    old = current(@row.reload)
    as_worker { assert worker.read!(@row.id, type: 2, **old).present? }
    submit_end
    assert_empty @row.details.dig("materials", "authorized_documents")
    as_worker do
      [ old, current(@row) ].each do |args|
        assert_raises(Patients::Denied) { worker.read!(@row.id, type: 2, **args) }
      end
      assert_raises(Patients::Denied) { Appointments::InvitationAccess.assigned(@session, id: @row.id, attempt: old[:attempt]) }
    end
  end

  test "default exact deadline, actual worker payee, no guess for missing commission" do
    Setting.find_by!(key: "commission").destroy!
    serving
    travel_to @at + 5.hours
    submit_end
    travel 24.hours - 1.second
    AppointmentCompletionWorker.new.perform
    assert_nil @row.reload.completed_at
    travel 1.second
    AppointmentCompletionWorker.new.perform
    assert_equal Time.current, @row.reload.completed_at
    assert_equal "review", @row.details.dig("commission", "status")
    assert_nil @row.details.dig("commission", "cents")
  end

  test "cash correction is a refund task only and refunded service is never silently reclassified" do
    serving(cash: true)
    interrupt
    resolve("not_started")
    assert @row.reload.cash_refund_pending?
    assert_equal 29800, @row.details.dig("unfulfilled", "refund_due")
    assert_equal 0, @row.refunded
    assert_nil @row.completed_at
    assert_nil @row.details["commission"]
    assert_equal :closed, confirm
  end

  test "early finish releases occupancy, retaining only travel from the last actual destination" do
    serving
    travel 2.hours
    Flow.agree_early!(@a, @row.id, version: version)
    submit_end
    [ @hospital.id, nil ].zip([ 10, 30 ]).each do |campus, minutes|
      facts = Appointments::Calendar.for_booking(taker_ids: [ @taker.id ], patient_id: @patient.id)
      busy = TakerCommitments.new(@taker, settings: @settings.settings, campus: campus, orders: facts,
        patient_id: @patient.id, presence: true)
      boundary = Time.current + minutes.minutes
      assert_equal "距上一单赶路时间不足", busy.conflict(boundary - 1.second, boundary + 1.hour)
      assert_nil busy.conflict(boundary, boundary + 1.hour)
    end
    assert_equal :completed, confirm
    travel 30.minutes
    assert_empty Appointments::Calendar.for_booking(taker_ids: [ @taker.id ])
  end

  test "automatic retries are isolated and an image alone satisfies the agreed requirement" do
    @service.update!(rules: @service.rules.merge("feedback_required" => true))
    serving
    travel_to @at + 5.hours
    submit_end(photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ])
    travel 24.hours
    callback = ->(log) { raise "audit" if log.action == "appointment.auto_completed" }
    begin
      Log.set_callback(:create, :before, callback)
      assert_equal [ @row.id ], Flow.run
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_nil @row.reload.completed_at
    assert_nil @row.details["commission"]
    assert_empty Flow.run
    assert_equal "completed", @row.reload.status
    assert_equal 1, @row.feedback_photos_attachments.count
  end

  private

  def submit_end(**args)
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload), **args) }
    @row.reload
  end

  def confirm = Flow.confirm!(@b, @row.id, version: version)

  def interrupt
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
  end

  def resolve(result, **params)
    Appointments::Completion.handle!(@desk, @row.id, version: version, decision: result, checks: %w[parties service],
      note: "已向双方核对实际情况", **params)
  end

  def change_case(group, key, field)
    @row.with_lock do
      ((@row.details[group] ||= {})[key] ||= {})[field] = Time.current.iso8601(6)
      @row.save!
      Flow.recheck!(@row.id)
    end
    @row.reload
  end

  def fail_log(action)
    callback = ->(log) { raise "log" if log.action == "appointment.#{action}" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { yield }
  ensure
    Log.skip_callback(:create, :before, callback)
  end
end
