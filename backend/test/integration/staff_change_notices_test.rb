require "test_helper"
require_relative "../support/staff_subscription_setup"

class StaffChangeNoticesTest < ActionDispatch::IntegrationTest
  include StaffSubscriptionSetup

  Change = Appointments::Change
  Projection = Appointments::StaffChangeNotice
  RETAINED = Projection::RESCHEDULED
  RELEASED = Projection::RELEASED
  APPLIED = "appointment.change_applied"

  setup { prepare_subscriptions }
  teardown { restore_subscriptions }

  test "only a confirmed reschedule addresses the accepted person once across applications" do
    template = authorize(RETAINED, @alternative)
    authorize(RELEASED)
    accepted
    previous = attempt
    offer = propose(@at + 30.minutes)
    assert_empty records(RETAINED)
    assert_empty records(RELEASED)
    result = answer(offer)
    assert_equal "applied", result["state"]
    event = latest
    assert_equal previous, attempt
    assert_equal @worker.id, @row.details.fetch("arrangement_history").last.fetch("prior_worker")
    2.times { Notice.publish(event.id) }
    row = records(RETAINED).sole
    assert_equal @alternative.id, row.payload.dig("target", "user_app_id")
    assert_equal 0, remaining(@alternative, template)
    assert_empty records(RELEASED)
    assert_empty records(APPLIED)
    assert_equal @row.scheduled_at.utc.iso8601(3), staff_request(assignment)["start_at"]
    deliver(row)
    assert_equal "sent", row.status
    assert_equal [ @worker.id, @alternative.id ], @channel.sent.sole.take(2)
    assert_equal({ "template_id" => template, "data" => { "thing1" => "预约安排有更新，请核对最新办理进度" } }, @channel.sent.sole.last)
    answer(offer, status: :conflict)
    Notice.publish(event.id)
    assert_equal row.id, records(RETAINED).sole.id
    assert_equal 1, @channel.sent.size
  end

  test "replacement releases only the old accepted worker and independently invites the new person once" do
    template = authorize(RELEASED)
    authorize(RETAINED)
    prepare_replacement
    invitation_template = authorize(INVITED, @next_identity)
    accepted
    former_path = assignment
    old_attempt = attempt
    answer(propose(@at, replace: true))
    event = latest
    refute_equal old_attempt, attempt
    assert_equal @next_person.id, @row.taker_id
    assert_equal "invited", @row.assignment["status"]
    staff_request(former_path, status: :not_found)
    staff_request(invitation, status: :not_found)
    invited = staff_request(invitation, app: @apps.first, headers: @next_headers)
    assert_equal attempt, invited.fetch("attempt_no")
    refute_includes invited.keys, "contact"
    2.times do
      Notice.publish(event.id)
      Notice.publish(latest(INVITED).id)
    end
    release = records(RELEASED).sole
    invitation_row = records(INVITED).sole
    assert_empty records(RETAINED)
    assert_equal @binding.id, release.payload.dig("target", "user_app_id")
    assert_equal @next_identity.id, invitation_row.payload.dig("target", "user_app_id")
    deliver(release)
    deliver(invitation_row)
    assert_equal [ @worker.id, @other.id ], @channel.sent.map(&:first)
    assert_equal({ "template_id" => template, "data" => { "thing1" => "原服务安排已解除" } }, @channel.sent.first.last)
    assert_equal invitation_template, @channel.sent.last.last.fetch("template_id")
    [ @row.order_no, old_attempt, attempt, @next_person.name, @next_person.nickname,
      @patient.name, @hospital.name, @row.scheduled_at.iso8601, @row.current_contact["name"], @row.current_contact["phone"] ].each do |value|
      refute_includes @channel.sent.first.last.to_json, value
    end
    staff_request("#{invitation}/response", { version: version, decision: "accept" }, app: @apps.first, headers: @next_headers)
    staff_request(former_path, status: :not_found)
    assert_nil Notice.publish(latest(INVITED).id)
    Notice.publish(event.id)
    assert_equal 1, records(RELEASED).count
    assert_equal 1, records(INVITED).count
    assert_equal 2, @channel.sent.size
  end

  test "rejected, unaccepted and reverted changes never grant a former worker message" do
    authorize(RELEASED)
    authorize(RETAINED)
    staff_booking
    answer(propose(@at + 30.minutes), decision: "decline")
    assert_empty records(RELEASED)
    prepare_replacement
    answer(propose(@at, replace: true))
    Notice.publish(latest.id)
    assert_empty records(RETAINED)
    assert_empty records(RELEASED)
    assert_empty @channel.sent
  end

  test "rollback and later accepted changes invalidate stale replay even when the worker and attempt are unchanged" do
    template = authorize(RETAINED, @binding, "long")
    accepted
    offer = propose(@at + 30.minutes)
    before = AppointmentNoticeWorker.jobs.size
    Order.transaction(requires_new: true) do
      answer(offer)
      assert_equal before, AppointmentNoticeWorker.jobs.size
      raise ActiveRecord::Rollback
    end
    assert_empty Log.where(action: APPLIED)
    assert_equal before, AppointmentNoticeWorker.jobs.size
    answer(offer)
    original = latest
    Notice.publish(original.id)
    first = records(RETAINED).sole
    answer(propose(@at + 1.hour))
    current = latest
    assert_not_equal original.id, current.id
    assert_nil Notice.publish(original.id)
    deliver(first)
    assert_predicate first, :disabled?
    assert_empty @channel.sent
    Notice.publish(current.id)
    latest_notice = records(RETAINED).order(:id).last
    deliver(latest_notice)
    assert_equal "sent", latest_notice.status
    assert_equal template, @channel.sent.sole.last.fetch("template_id")
    assert_equal 2, records(RETAINED).count
  end

  test "a withdrawal during lookup cannot redirect a release to another application" do
    original = authorize(RELEASED)
    backup = bind(@alternative, "once", RELEASED)
    grant(@alternative, backup)
    prepare_replacement
    accepted
    answer(propose(@at, replace: true))
    event = latest
    Notice.publish(event.id)
    row = records(RELEASED).sole
    @channel.check = -> { Subscriptions.receive!(receipt(@binding, original, decision: "revoke")) }
    deliver(row)
    assert_predicate row, :disabled?
    assert_equal 0, remaining(@binding, original)
    assert_equal 1, remaining(@alternative, backup)
    Notice.publish(event.id)
    assert_equal row.id, records(RELEASED).sole.id
    assert_empty @channel.sent
  end

  test "a rebound original identity cannot receive pending work on behalf of its predecessor" do
    authorize(RETAINED)
    accepted
    answer(propose(@at + 30.minutes))
    Notice.publish(latest.id)
    row = records(RETAINED).sole
    successor = User.create!(platform: "wechat")
    UserApp.where(id: @binding.id).update_all(user_id: successor.id)
    deliver(row)
    assert_predicate row, :disabled?
    assert_empty @channel.sent
    assert_nil successor.reload.login_profile["subscriptions"]
  end

  test "an invalid change history releases the hold without sending" do
    template = authorize(RETAINED)
    accepted
    answer(propose(@at + 30.minutes))
    event = latest
    Notice.publish(event.id)
    row = records(RETAINED).sole
    modified = @row.details.deep_dup
    modified.fetch("arrangement_history").last["prior_worker"] = @other.id
    Order.where(id: @row.id).update_all(details: modified)
    deliver(row)
    assert_predicate row, :disabled?
    assert_equal 1, remaining(@binding, template)
    assert_empty @channel.sent
  end

  test "no approved template or grant means the worker still sees their rescheduled appointment without an external message" do
    assert_raises(Unavailable) { bind(@binding, "once", RELEASED, mapping: { thing1: "deadline" }) }
    assert_raises(Unavailable) { bind(@binding, "once", RETAINED, mapping: { thing1: "tip", time2: "occurred_at" }) }
    assert_raises(Unavailable) { bind(@binding, "once", APPLIED) }
    enable(@binding, "once", RETAINED)
    accepted
    answer(propose(@at + 30.minutes))
    2.times { Notice.publish(latest.id) }
    assert_empty records(RETAINED)
    assert_empty records(APPLIED)
    assert_equal 1, Log.where(action: "notification.staff_skipped", target_id: @row.id).count
    assert_equal @row.scheduled_at.utc.iso8601(3), staff_request(assignment)["start_at"]
    assert_empty @channel.sent
  end

  test "the same approved change independently addresses the configured buyer official account and the staff subscription" do
    template = authorize(RETAINED)
    configure_buyer
    accepted
    answer(propose(@at + 30.minutes))
    event = latest
    2.times { Notice.publish(event.id) }
    buyer = records(APPLIED).sole
    staff = records(RETAINED).sole
    assert_equal event.id, buyer.payload.dig("target", "order_notice", "event_id")
    assert_equal event.id, staff.payload.dig("target", "staff_notice", "event_id")
    assert_equal @fan.id, buyer.payload.dig("target", "user_app_id")
    assert_equal @binding.id, staff.payload.dig("target", "user_app_id")
    refute_equal buyer.idempotency_key, staff.idempotency_key
    deliver(buyer)
    deliver(staff)
    assert_equal [ "sent", "sent" ], [ buyer.status, staff.status ]
    assert_equal [ @fan.openid, "buyer-template" ], @official_sent.sole.values_at("touser", "template_id")
    assert_equal [ @binding.openid, template ], [ @channel.sent.sole[3], @channel.sent.sole.last["template_id"] ]
    assert_empty records(RELEASED)
  end

  test "the historical change alone cannot prove a new invitation and a template cannot be swapped on replay" do
    template = authorize(RELEASED)
    prepare_replacement
    accepted
    answer(propose(@at, replace: true))
    event = latest
    Order.transaction(requires_new: true) do
      latest(INVITED).delete
      Notice.publish(event.id)
      assert_empty records(RELEASED)
      raise ActiveRecord::Rollback
    end
    Notice.publish(event.id)
    row = records(RELEASED).sole
    bind(@binding, "once", RELEASED)
    deliver(row)
    assert_predicate row, :disabled?
    assert_equal 1, remaining(@binding, template)
    assert_empty @channel.sent
  end

  private

  def configure_buyer
    official = App.create!(provider: "wechat", app_type: "official_account", appid: "wxBuyerChange", nickname: "虚构变更进度",
      open_platform_account: @apps.first.open_platform_account)
    configure_account(official)
    official.update!(verified_digest: AppConfiguration.new(official).digest(official.appsecret))
    @group.update!(settings: { unionid_app_groups: [ [ *@apps, official ].map(&:appid) ] })
    @buyer.user_apps.update_all(unionid: "buyer-shared")
    @fan = UserApp.create!(app: official, user: @buyer, openid: "buyer-official", unionid: "buyer-shared")
    @fan.create_official_account_fan!(subscribed: true, observed_at: Time.current)
    settings = Setting.find_by!(key: "notifications")
    settings.update!(settings: settings.settings.deep_merge("events" => { APPLIED => { "enabled" => true } }))
    @official_sent = []
    template = { template_id: "buyer-template", title: "变更进度", content: "提示：{{thing1.DATA}}" }
    @stubs.get("/cgi-bin/template/get_all_private_template") { response_for(template_list: [ template ]) }
    @stubs.get("/cgi-bin/user/info") { response_for(openid: @fan.openid, subscribe: 1, unionid: @fan.unionid) }
    @stubs.post("/cgi-bin/message/template/send") do |env|
      @official_sent << JSON.parse(env.body)
      response_for(errcode: 0, msgid: 1)
    end
    source = @apps.first
    source.with_lock { Appointments::NoticeAccount.new(source).change!(official.id.to_s, @manager) }
    Notifications::TemplateMessages.new(official).bind!(event: APPLIED, template_id: template[:template_id],
      mapping: { thing1: "tip" }, revision: Notifications::AccountConfiguration.new(official).revision, actor: @manager)
  end

  def authorize(key, identity = @binding, kind = "once")
    template = enable(identity, kind, key)
    grant(identity, template, kind)
    template
  end

  def accepted
    staff_booking
    accept_staff_order
    @row.reload
  end

  def latest(action = APPLIED)
    Log.where(category: "appointment", action: action, target_type: "Order", target_id: @row.id).order(:id).last!
  end

  def records(key) = Notification.where(subject: @row, event: key)

  def prepare_replacement
    @next_person = Taker.create!(area: @area, user: @other, name: "测试乙", nickname: "另一人", status: 1,
      phone: "13000000999", profile: @taker.profile)
    @next_identity = UserApp.for_app(@apps.first).find_by!(user: @other)
    @next_identity.update!(unionid: "new-staff-union")
    @next_headers = switch(token_for(@next_identity), app: @apps.first)
  end

  def propose(time, replace: false)
    input = replace ? { kind: "replace", reason: "希望安排其他人员" } : { kind: "reschedule", start_at: time.utc.iso8601(3) }
    buyer_action("request", input.merge(version: version))
    ticket = Change.options(@desk, @row.id, version: version, at: time).sole.ticket
    Change.propose!(@desk, @row.id, version: version, ticket: ticket)
    buyer_action("receipt", { version: version })
  end

  def answer(offer, decision: "agree", status: :ok)
    body = { version: offer.fetch("version"), decision: decision }
    body[:confirmed_duplicates] = offer.fetch("duplicates") if decision == "agree"
    buyer_action("response", body, status: status, app: @apps.last)
  end

  def buyer_action(action, input, status: :ok, app: @apps.first)
    headers = headers_for(token_for(UserApp.for_app(app).find_by!(user: @buyer)))
    post staff_path("appointments/#{@row.order_no}/change/#{action}", app), params: input, headers: headers, as: :json
    assert_response status
    @row.reload
    response.parsed_body
  end
end
