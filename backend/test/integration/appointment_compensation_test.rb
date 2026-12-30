require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative "../support/#{name}" }

class AppointmentCompensationTest < ActionDispatch::IntegrationTest
  include AppointmentService
  include AppointmentRefundChannel
  Claim = Appointments::Compensation
  Decision = Appointments::CompensationReview
  Refund = Appointments::RefundReview

  setup do
    @reference_setting = Setting.create!(key: "withdrawal", settings: { compensation_cents: 2500 })
    @sent = 0
    @reference = "500000000000000000001"
  end

  test "one manual refund plus one independent compensation, with rollback and no extra task for responsibility" do
    cash_cancel(arrived: true)
    claim
    sign_in @desk
    get admins_root_path
    %w[aftercare compensation].each { |kind| assert_select "[data-task=?] strong", kind, text: "1" }
    get admins_tasks_path(q: @row.order_no)
    assert_select "tbody tr", count: 2
    assert_equal %w[cancellation compensation], css_select("tbody a").map { |a| URI(a["href"]).fragment }.sort
    assert_not_includes response.body, "地铁换乘"
    assert_not_includes response.body, "已出发后"
    assert_not_includes response.body, "attachment_ids"
    approve_refund
    get admins_tasks_path(q: @row.order_no)
    assert_select "tbody tr", count: 1, text: /补偿申请/
    fail_log = ->(log) { raise "audit" if log.action == "appointment.compensation_approved" }
    begin
      Log.set_callback(:create, :before, fail_log)
      assert_no_difference("Fund.count") { assert_raises(RuntimeError) { decide } }
    ensure
      Log.skip_callback(:create, :before, fail_log)
    end
    get admins_tasks_path(desk: "compensation")
    link = css_select("tbody a").first["href"]
    assert_equal "compensation", URI(link).fragment
    decide
    get admins_tasks_path(desk: "compensation")
    assert_select "tbody tr", count: 0
    get link
    assert_select "#compensation"
    assert_select "[data-bs-target='#compensation-decision']", count: 0
  end

  test "an automatic plan only needs a manual check after the worker applies and before the transfer" do
    auto do
      cash_cancel
      Refund.automatic!(@row.id)
      sign_in @desk
      get admins_tasks_path(desk: "aftercare")
      assert_select "tbody tr", count: 0
      claim
      decide("rejected", "")
      get admins_tasks_path(desk: "aftercare")
      assert_select "tbody tr", count: 1, text: /核实原单全退/
      assert_equal "compensation", URI(css_select("tbody a").first["href"]).fragment
      Decision.confirm_refund!(@desk, @row.id, version: version, checked: "1")
      get admins_tasks_path(desk: "aftercare")
      assert_select "tbody tr", count: 0
      assert_equal "approved", channel_item["status"]

      viewer = create_authorized_admin!(username: "another_handler", role: "customer_service")
      desk = Admins::SharedTasks.new(Admins::UserAccess.new(viewer))
      statements = []
      capture = ->(*args) { statements << args.last.fetch(:sql) }
      ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
        assert_equal 0, desk.summary.fetch("aftercare")
        assert_empty desk.list(desk: "aftercare").to_a
      end
      assert_empty statements.grep(/FOR (?:NO KEY )?(?:SHARE|UPDATE)|FOR KEY SHARE|INSERT INTO|DELETE FROM/i)
      assert Decision.refund_confirmed?(@row.reload)

      check = @row.cancellation.fetch("full_refund_check")
      basis = Decision.send(:refund_basis, @row, check)
      check["proof"] = Decision.send(:refund_verifier).generate(basis, expires_in: 1.second)
      @row.update_column(:details, @row.details)
      travel 2.seconds do
        assert_equal 1, desk.summary.fetch("aftercare")
        refute Decision.refund_confirmed?(@row.reload)
      end
      assert_equal 0, desk.summary.fetch("aftercare")
      Setting.find_by!(key: "admin_user_access:#{@desk.id}").destroy!
      assert_equal 1, desk.summary.fetch("aftercare")
      refute Decision.refund_confirmed?(@row.reload)
    end
  end

  test "cash refund and an independent travel credit on the cancelled order" do
    cash_cancel(arrived: true)
    record = claim
    assert_equal "pending", record["status"]
    assert_equal record, claim
    assert_equal 1, @row.reload.compensation_photos.count
    sign_in create_authorized_admin!(username: "travel_editor", role: "operator")
    get admins_withdrawal_settings_path
    assert_equal "25", css_select("#withdrawal_compensation").sole["value"]
    patch admins_withdrawal_settings_path, params: { withdrawal: { revision: css_select("#withdrawal_revision").sole["value"],
      minimum: "10", fee: "0", limit: "1", wechat: "0", bank: "0", compensation: "8.01" } }
    assert_response :see_other
    assert_equal 801, @reference_setting.reload.settings["compensation_cents"]
    assert_equal 2500, @row.reload.compensation["reference_cents"]
    refund
    assert_equal 27000, @row.reload.refunded
    assert_equal "pending", @row.compensation["status"]
    decide
    assert_equal 3000, @worker.reload.balance
    assert_nil Appointments::InvitationNotice.publish(Log.find_by!(action: "appointment.compensation_requested", target_id: @row.id).id)
    assert_equal :pending, Appointments::InvitationNotice.publish(Log.find_by!(action: "appointment.compensation_approved", target_id: @row.id).id)
    assert_equal [ 3000, 6, 0 ], Fund.find_by!(order: @row).values_at(:amount, :kind, :frozen_change)
    assert_equal "approved", claim["status"]
    assert_raises(Catalog::Error) { decide }
    assert_equal 1, Fund.where(order: @row).count
    assert_equal [ "cancelled", nil, 27000 ], @row.reload.values_at(:status, :completed_at, :refunded)
    assert_empty @row.details.slice("commission", "commission_payee_id")
    assert_equal 0, @buyer.reload.points
    assert_equal 0, @buyer.balance
    @row.compensation["amount_cents"] = 500
    refute @row.save
  end

  test "after a successful refund no prior departure click is required and a denial gives its reason" do
    cash_cancel
    refund
    previous = @row.reload.refund.deep_dup
    claim
    decide("rejected", nil)
    result = Claim.read(@session, @row.id, attempt: @attempt)
    assert_equal "rejected", result["status"]
    assert_equal "双方核实本次行程", result["reason"]
    assert_equal previous, @row.reload.refund
    assert_equal result, claim
    assert_empty Fund.where(order: @row)
    assert_equal 0, @worker.reload.balance
    refute_includes @row.details.to_json, "地铁换乘"
    refute_includes Log.where(target_type: "Order", target_id: @row.id).pluck(:details).to_json, "双方核实本次行程"
  end

  test "automatic refund before approval turns manual and full amount remains available" do
    auto do
      cash_cancel
      assert_equal "auto_service", channel_item["decision"]
      claim
      assert_equal "manual", channel_item["decision"]
      assert_nil Refund.automatic!(@row.id)
      decide
      refund
      assert_equal 27000, @row.reload.refunded
      assert_equal 3000, @worker.reload.balance
    end
  end

  test "automatic approval needs independent confirmation before dispatch while compensation remains pending" do
    auto do
      cash_cancel
      Refund.automatic!(@row.id)
      item = channel_item
      assert_equal "approved", item["status"]
      @number, @amount = item.values_at("refund_no", "amount_cents")
      claim
      assert_raises(Catalog::Error) { Refund.verify_approval!(@row.reload) }
      sign_in @desk
      get admins_order_path(@row)
      %w[refund decision].each do |action|
        assert_select "button[type=button][data-bs-target=?] svg.icon", "#compensation-#{action}"
      end
      post compensation_review_admins_order_path(@row), params: {
        compensation_review: { version: @row.lock_version, decision: "refund", checked: "1" }
      }
      assert_response :redirect
      assert_equal item, channel_item
      @row.cancellation["full_refund_check"]["at"] = 1.day.ago.iso8601
      assert_raises(Catalog::Error) { Refund.verify_approval!(@row) }
      @desk.update!(enabled: false)
      assert_raises(Catalog::Error) { Refund.verify_approval!(@row.reload) }
      @desk.update!(enabled: true)
      Refund.verify_approval!(@row.reload)
      @runner = Appointments::RefundExecution.new(@row.id, refund_no: @number, http: HttpConnection)
      send_once
      assert_equal "processing", channel_item["status"]
      assert_equal "pending", @row.compensation["status"]
      lookup { receipt("SUCCESS", cash: @amount, query: true) }
      @runner.run!
      assert_equal 27000, @row.reload.refunded
    end
  end

  test "a request during channel processing leaves the original attempt intact" do
    cash_cancel
    approve_refund
    send_once
    item = channel_item.deep_dup
    claim
    assert_equal item, channel_item
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    assert_equal 27000, @row.reload.refunded
    assert_equal 1, @sent
  end

  test "late request after manual approval does not invalidate refund facts" do
    cash_cancel
    approve_refund
    claim
    @taker.update_columns(user_id: @other.id)
    send_once
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    decide
    assert_equal 27000, @row.reload.refunded
    assert_equal 3000, @worker.reload.balance
    assert_equal 0, @other.reload.balance
    assert_equal "approved", Claim.read(@session, @row.id, attempt: @attempt)["status"]
    assert_raises(Patients::Denied) { Claim.read(@c, @row.id, attempt: @attempt) }
  end

  test "only the original verified worker can file and access nonpublic materials" do
    @row = booked
    close
    assert_raises(Patients::Denied) { submit_claim }
    assert_raises(Patients::Denied) { as_worker { submit_claim(@a) } }
    assert_raises(Patients::Denied) { as_worker { submit_claim(@session, attempt: "elsewhere") } }
    assert_raises(Catalog::Error) { as_worker { submit_claim(@session, at: Time.current + 4.minutes) } }
    assert_raises(Catalog::Error) { as_worker { submit_claim(@session, photos: []) } }
    assert_raises(MediaUpload::Invalid) { as_worker { submit_claim(@session, photos: [ fixture_file_upload("storage.png", "image/jpeg") ]) } }
    assert_empty @row.reload.compensation_photos
    photo = claim.fetch("attachment_ids").sole
    type, body = Claim.photo(@session, @row.id, attempt: @attempt, attachment_id: photo)
    assert_equal "image/jpeg", type
    refute_equal body, @row.reload.compensation_photos.first.blob.download
    assert_equal [ type, body ], Claim.staff_photo(@desk, @row.id, attachment_id: photo, download: true)
    assert_raises(Patients::Denied) { Claim.photo(@a, @row.id, attempt: @attempt, attachment_id: photo) }
    assert_raises(Patients::Denied) { Claim.staff_photo(@desk, @row.id, attachment_id: photo + 1) }
    assert_raises(Patients::Denied) { as_worker { Appointments::InvitationAccess.assigned(@session, id: @row.id, attempt: @attempt) } }
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { decide }
    assert_raises(Patients::Denied) { Claim.staff_photo(@desk, @row.id, attachment_id: photo) }
  end

  test "only a confirmed absence with archived arrival supports a no-show payment" do
    @row = booked
    @attempt = @row.assignment["attempt_no"]
    travel_to @at
    confirmed(@row)
    as_worker do
      Arrival.contact!(@session, @row.id, **current(@row), result: "unreachable")
      travel_to @at + 35.minutes
      Arrival.report!(@session, @row.id, **current(@row.reload))
    end
    handle(@row.reload, "absent")
    claim
    data = @row.reload.details.deep_dup
    @row.details["arrival_history"].last.delete("arrived_at")
    @row.update_column(:details, @row.details)
    assert_raises(Patients::Denied) { decide }
    @row.update_column(:details, data)
    decide
    assert_equal 3000, @worker.reload.balance
  end

  test "desk verifies buyer cancellation before check-in, proof cannot be reused across orders" do
    @reference_setting.destroy!
    @row = booked
    @attempt = @row.assignment["attempt_no"]
    travel_to @at
    handle(@row, "cancel")
    photo = claim["attachment_ids"].sole
    assert_nil @row.reload.compensation["reference_cents"]
    decide
    @at += 1.day
    @row = booked(key: "later")
    close
    other = claim["attachment_ids"].sole
    refute_equal photo, other
    assert_raises(Patients::Denied) { Claim.photo(@session, @row.id, attempt: @attempt, attachment_id: photo) }
    assert_raises(Patients::Denied) { Claim.staff_photo(@desk, @row.id, attachment_id: photo, download: true) }
    @row.reload.compensation["attachment_ids"] = [ photo ]
    refute @row.save
    @row.reload.compensation_photos.first.purge
    assert_raises(ActiveRecord::RecordNotFound) { decide }
    assert_equal 3000, @worker.reload.balance
  end

  test "no accepted round, wrong historical account and a missing event cannot create an application" do
    @row = booked(accept: false)
    close
    assert_raises(Patients::Denied) { claim }
    @at += 1.day
    @row = booked(key: "later")
    close
    original = @row.details.deep_dup
    @row.update_columns(details: original.deep_merge("assignment" => { "taker_user_id" => @other.id }))
    assert_raises(Patients::Denied) { claim }
    @row.update_columns(details: original)
    Log.where(target_id: @row.id, target_type: "Order", action: "appointment.accepted").delete_all
    assert_raises(Patients::Denied) { claim }
    assert_empty @row.reload.compensation_photos
  end

  test "started service does not qualify" do
    serving
    @attempt = @row.assignment["attempt_no"]
    assert_raises(Patients::Denied) { claim }
    assert_empty Fund.where(order: @row)
  end

  test "failed log rolls back the whole credit and retry is safe" do
    @row = booked
    close
    claim
    assert_raises(Catalog::Error) { decide("approved", "0") }
    assert_raises(Catalog::Error) { decide("approved", "12.345") }
    assert_raises(Catalog::Error) { decide("rejected", "10") }
    original = Log.method(:record!)
    begin
      Log.define_singleton_method(:record!) { |**| raise "audit failed" }
      assert_raises(RuntimeError) { decide }
    ensure
      Log.define_singleton_method(:record!, original)
    end
    assert_equal "pending", @row.reload.compensation["status"]
    assert_empty Fund.where(order: @row)
    assert_equal 0, @worker.reload.balance
    decide
    assert_equal 3000, @worker.reload.balance
  end

  test "desk handles only this order, privileged operators reconcile receipt with no exposure of journey" do
    @row = booked
    close
    id = claim["attachment_ids"].sole
    sign_in @desk
    get admins_orders_path(cancellation: "compensation")
    assert_response :success
    assert_includes response.body, @row.order_no
    get admins_order_path(@row)
    assert_response :success
    assert_select "#compensation", text: /地铁换乘/
    assert_select "#compensation .card-header .btn:not(.btn-sm)[data-bs-target='#compensation-decision']"
    assert_select "#compensation-decision input[name='compensation_review[amount]']:not([value])"
    assert_select "#compensation-decision .admin-detail-field.g-col-md-6", count: 6
    path = compensation_review_admins_order_path(@row, cancellation: "compensation", page: 2)
    data = { version: @row.reload.lock_version, decision: "approved", checked: "1", reason: "双方核对行程" }
    post path, params: { compensation_review: data.merge(user_id: @other.id) }
    assert_response :bad_request
    post path, params: { compensation_review: data }
    assert_response :unprocessable_content
    assert_select "#compensation-decision[data-reopen] textarea", text: "双方核对行程"
    proof = compensation_photo_admins_order_path(@row)
    post proof, params: { attachment_id: id, mode: "download" }
    assert_response :success
    assert_equal "image/jpeg", response.media_type
    assert_includes response.headers["Content-Disposition"], "attachment"
    assert_includes response.headers["Cache-Control"], "no-store"
    post path, params: { compensation_review: data.merge(amount: "30") }
    assert_redirected_to admins_order_path(@row, cancellation: "compensation", page: 2, anchor: "compensation")
    follow_redirect!
    assert_select "#compensation", text: /核准补偿 30 元/
    %w[办理依据 申请原因 实际行程].each { |label| assert_select "#compensation .timeline dt", text: label }
    assert_select "a[href*='income=compensation']", count: 0
    get admins_commissions_path(income: "compensation")
    assert_response :forbidden
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.last.id ]))
    post proof, params: { attachment_id: id, mode: "view" }
    assert_response :not_found
    post path, params: { compensation_review: data.merge(amount: "30") }
    assert_response :not_found
    audit = Log.find_by!(target_type: "Order", target_id: @row.id, action: "appointment.compensation_approved")
    get admins_operation_log_path(audit)
    assert_response :not_found
    sign_out @desk
    admin = create_authorized_admin!(username: "pay_admin", role: "operator")
    sign_in admin
    get admins_user_path(@worker)
    assert_select "a[href*='income=compensation'][href*='payee_id=']"
    get admins_taker_path(@taker)
    assert_select "a[href*='income=compensation'][href*='taker_id=']"
    get admins_commissions_path(income: "compensation", q: @worker.user_no, date_range: Date.current.iso8601, app_id: @row.app_id)
    assert_response :success
    assert_select "tbody tr", count: 1
    assert_includes response.body, "30 元"
    refute_includes response.body, "地铁换乘"
    assert_select "a[href=?]", admins_order_path(@row, anchor: "compensation")
    get admins_commissions_path
    assert_select "tbody tr", count: 0
    get admins_commissions_path(income: "compensation", taker_id: @taker.id)
    assert_select "tbody tr", count: 1
    get admins_commissions_path(income: "compensation", payee_id: @worker.id)
    assert_select "tbody tr", count: 1
    get admins_commissions_path(income: "compensation", app_id: @apps.last.id)
    assert_select "tbody tr", count: 0
    grant = Setting.find_by!(key: "admin_user_access:#{admin.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @buyer.id ]))
    get admins_commissions_path(income: "compensation")
    assert_select "tbody tr", count: 0
    get admins_commissions_path(income: "compensation", payee_id: @worker.id)
    assert_response :not_found
  end

  test "departure at acceptance still requires evidence and a manual decision" do
    cash_cancel
    accepted = Time.iso8601(@row.assignment.fetch("accepted_at"))
    as_worker do
      assert_raises(Catalog::Error) { submit_claim(at: accepted - 1.second) }
      assert_raises(Catalog::Error) { submit_claim(at: accepted, photos: []) }
      assert_equal "pending", submit_claim(at: accepted)["status"]
    end
    assert_empty Fund.where(order: @row)
    decide("rejected", nil)
    assert_equal "rejected", @row.reload.compensation["status"]
    assert_empty Fund.where(order: @row)
  end

  test "departure in the cancellation second is reviewable without advancing a second into the next interval" do
    cash_cancel
    requested = Time.iso8601(@row.cancellation.fetch("requested_at"))
    as_worker do
      assert_raises(Catalog::Error) { submit_claim(at: requested + 1.second) }
      assert_equal "pending", submit_claim(at: requested.change(usec: 500_000))["status"]
    end
    assert_empty Fund.where(order: @row)
    decide("rejected", nil)
    assert_empty Fund.where(order: @row)
  end

  test "departure at arrival can be submitted and never grants an automatic payment" do
    cash_cancel(arrived: true)
    arrival = Time.iso8601(@row.details.fetch("arrival_history").last.fetch("arrived_at"))
    as_worker do
      assert_raises(Catalog::Error) { submit_claim(at: arrival + 1.second) }
      assert_equal "pending", submit_claim(at: arrival)["status"]
    end
    assert_equal 1, @row.reload.compensation_photos.count
    assert_empty Fund.where(order: @row)
  end

  private

  def auto
    flow = Appointments::CancellationRefund
    original = flow.evidence_reader
    flow.evidence_reader = lambda do |row|
      { order_id: row.id, payment_no: row.payment_no, reference: "verified", party: "user", not_arrived: true,
        no_complaint: true, no_dispute: true, no_compensation: true, no_pending_gift: true, no_anomaly: true }
    end
    yield
  ensure
    flow.evidence_reader = original
  end

  def channel_item = @row.reload.cancellation_request

  def cash_cancel(arrived: false)
    @version = "v3"
    @service.update!(price: 27000)
    @values[:service_version] = @service.lock_version
    @row = submit
    start(@row)
    notify(@row, data(@row))
    assert_response :success
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    close(arrived: arrived)
  end

  def close(arrived: false)
    @attempt = @row.reload.assignment.fetch("attempt_no")
    travel_to @at
    confirmed(@row) if arrived
    @row = Appointments::Cancellation.request!(@b, @row.id, version: @row.lock_version, reason: "time")
  end

  def approve_refund
    preview = Refund.preview(@desk, @row.id)
    item = Refund.approve!(@desk, @row.id, ticket: preview.ticket, note: "双方确认未开始全退")
    @number, @amount = item.values_at("refund_no", "amount_cents")
    @runner = Appointments::RefundExecution.new(@row.id, refund_no: @number, http: HttpConnection)
  end

  def refund
    approve_refund
    send_once
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
  end

  def submit_claim(session = @session, attempt: @attempt, at: @at - 20.minutes, photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ])
    Claim.request!(session, @row.id, attempt: attempt, departed_at: at, journey: "地铁换乘公交前往预约地点",
      reason: "已出发后用户取消", photos: photos)
  end

  def claim = as_worker { submit_claim }

  def decide(decision = "approved", amount = "30.00")
    Decision.call(@desk, @row.id, version: @row.reload.lock_version, decision: decision, amount: amount, reason: "双方核实本次行程", checked: "1")
  end
end
