require "test_helper"
require_relative "../support/mini_program_staff_orders"

class MiniProgramStaffOrdersTest < ActionDispatch::IntegrationTest
  include MiniProgramStaffOrders

  setup { prepare_staff }

  test "only this round is visible before acceptance and the confirmed assignment discloses only its contact" do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
    card = pass_card
    staff_booking(card: card)
    original = @row.attributes
    @capture = true
    offer = page("invitations").sole
    assert_equal %w[area attempt_no commission deadline hospital number patient service start_at version], offer.keys.sort
    assert_equal [ @row.order_no, attempt, version, "样＊＊", @hospital.name, @at.utc.iso8601(3), @row.invitation_due.utc.iso8601(3) ],
      offer.values_at("number", "attempt_no", "version", "patient", "hospital", "start_at", "deadline")
    assert_equal({ "cents" => 15040, "rate_bps" => 8000, "mode" => "rate", "settle_days" => 3 }, offer["commission"])
    assert_equal offer, staff_request(invitation)
    refute_match(/样本|00000|contact|address|paid|payment/, response.body)
    assert_equal original, @row.reload.attributes
    staff_request(assignment, status: :not_found)
    assert_empty page("appointments")
    result = accept_staff_order
    assert_equal({ "number" => @row.order_no, "attempt_no" => attempt, "version" => version, "result" => "accepted" }, result)
    assert_equal "scheduled", @row.status
    assert_empty page("invitations")
    summary = page("appointments").sole
    assert_equal %w[area attempt_no hospital number service start_at status version], summary.keys.sort
    detail = staff_request(assignment)
    assert_equal summary, detail.slice(*summary.keys)
    assert_equal %w[address area arrival attempt_no contact feedback_required hospital number patient service start_at started_at status version], detail.keys.sort
    assert_equal [ "样本甲", { "name" => "样本乙", "phone" => "00000" }, nil, nil, nil, false ],
      detail.values_at("patient", "contact", "address", "arrival", "started_at", "feedback_required")
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    assert_nil @row.payment_no
    assert_equal 1, Log.where(action: "appointment.accepted").count
    @capture = false
    staff_request(invitation, status: :not_found)
    reject("#{invitation}/response", { version: offer["version"], decision: "accept" }, :not_found)
    assert_equal 1, Log.where(action: "appointment.accepted").count
  end

  test "decline releases only the invitation and an old round never follows a new dispatch" do
    staff_booking(direct: false)
    old = invitation
    @capture = true
    prior = staff_request(old)
    body = { version: prior["version"], decision: "decline", reason: "travel" }
    result = staff_request("#{old}/response", body)
    assert_equal [ @row.order_no, prior["attempt_no"], version, "declined" ], result.values_at("number", "attempt_no", "version", "result")
    assert_nil @row.taker_id
    assert_equal "travel", @row.assignment["reason"]
    assert_empty page("invitations")
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    assert_equal "covered", @row.payment_status
    @capture = false
    manual_invite
    refute_equal old, invitation
    staff_request(old, status: :not_found)
    reject("#{old}/response", body.merge(version: version), :not_found)
    assert_equal attempt, page("invitations").sole["attempt_no"]
    assert_equal "accepted", accept_staff_order["result"]
    assert_equal 1, Log.where(action: "appointment.declined").count
  end

  test "rest blocks new invitations but permits active work until the assignment or access is withdrawn" do
    staff_booking
    @taker.update!(status: 4)
    assert_empty page("invitations")
    staff_request(invitation, status: :not_found)
    reject("#{invitation}/response", { version: version, decision: "accept" }, :not_found)
    @taker.update!(status: 1)
    accept_staff_order
    @taker.update!(status: 4)
    assert_equal @row.order_no, page("appointments").sole["number"]
    assert_equal "样本甲", staff_request(assignment)["patient"]
    @taker.update!(status: 3)
    staff_request(assignment, status: :conflict)
    @taker.update!(status: 4)
    staff_request(assignment, status: :conflict)
    @headers = switch(@token)
    @buyer.update!(status: "disabled")
    assert_empty page("appointments")
    staff_request(assignment, status: :not_found)
    @buyer.update!(status: "active")
    @patient.update_column(:deleted_at, Time.current)
    staff_request(assignment, status: :not_found)
  end

  test "foreign accounts, another device and an old role version never acquire order information" do
    staff_booking
    body = { version: version, decision: "accept" }
    path = "#{invitation}/response"
    reject(path, body, :unauthorized, headers: {})
    reject(path, body, :unauthorized, app: @apps.first)
    reject(path, body, :conflict, headers: headers_for(@token))
    other_token = token_for(@binding)
    device = switch(other_token)
    reject(path, body, :conflict, headers: headers_for(other_token).merge(@headers.slice("X-Role-Version")))
    switch(@token, "user")
    reject(path, body, :conflict)
    switch(@token)
    reject(path, body, :conflict)
    other = UserApp.for_app(@apps.first).find_by!(user: @other)
    Taker.create!(area: @area, user: @other, name: "样本丙", nickname: "小丙", phone: "13000000111", status: 1)
    foreign = switch(token_for(other), app: @apps.first)
    assert_empty staff_request("staff/invitations", headers: foreign, app: @apps.first)["items"]
    reject(path, body, :not_found, headers: foreign, app: @apps.first)
    @headers = device
    accept_staff_order
    staff_request(assignment, status: :not_found, headers: foreign, app: @apps.first)
    staff_request(assignment, status: :conflict, headers: @buyer_headers, app: @apps.first)
  end

  test "closed invitations disappear before the timeout job runs and cannot be answered" do
    staff_booking
    travel_to @row.invitation_due, with_usec: true
    assert_empty page("invitations")
    staff_request(invitation, status: :not_found)
    reject("#{invitation}/response", { version: version, decision: "decline", reason: "personal" }, :not_found)
    assert_equal "invited", @row.assignment["status"]
  end

  test "an inactive slot, an altered version, self assignment or unverified payment stops acceptance" do
    staff_booking
    path = "#{invitation}/response"
    body = { version: version, decision: "accept" }
    reject(path, body.merge(version: version + 1), :conflict)
    @taker.update!(profile: { schedule: {} })
    reject(path, body, :conflict)
    @row.update_column(:payment, @row.payment.merge("issue" => "unknown"))
    assert_empty page("invitations")
    reject(path, body, :not_found)
    @taker.update!(user: @buyer)
    @headers = switch(token_for(UserApp.for_app(@program).find_by!(user: @buyer)))
    assert_empty page("invitations")
    reject(path, body, :not_found)
    assert_empty Log.where(action: "appointment.accepted")
  end

  test "exact query and JSON shapes only, the original mode, eligibility and audit are enforced" do
    old = ENV["STARTER_DEMO_MODE"]
    staff_booking
    [ "?before_id=0", "?before_id=1&before_id=2", "?owner=1", "?before_id=9007199254740992" ].each do |extra|
      staff_request("staff/invitations#{extra}", status: :bad_request)
    end
    assert_empty staff_request("staff/invitations?before_id=#{@row.id}")["items"]
    staff_request("#{invitation}?version=1", status: :bad_request)
    path = "#{invitation}/response"
    body = { version: version, decision: "accept" }
    [ {}, [], body.merge(decision: "decline"), body.merge(decision: "decline", reason: "unknown"), body.merge(reason: "time"),
      body.merge(user_id: @worker.id), body.merge(attempt_no: attempt), body.merge(role: "staff"), body.merge(version: 2**53),
      body.merge(version: "1"), body.merge(decision: "cancel") ].each { |input| reject(path, input, :bad_request) }
    post staff_path(path), headers: @headers, params: body
    assert_response :bad_request
    post staff_path(path), headers: @headers.merge("CONTENT_TYPE" => "application/json"), params: body.to_json.sub("{", '{"version":0,')
    assert_response :bad_request
    ENV["STARTER_DEMO_MODE"] = "1"
    reject(path, body, :unprocessable_content)
    ENV["STARTER_DEMO_MODE"] = old
    callback = ->(event) { raise Catalog::Error, "虚构隐私" if event.action == "appointment.accepted" }
    begin
      Log.set_callback(:create, :before, callback)
      reject(path, body, :conflict)
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_equal "accepted", accept_staff_order["result"]
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  private

  def page(name)
    result = staff_request("staff/#{name}")
    assert_equal %w[items next_before_id], result.keys.sort
    assert_nil result["next_before_id"]
    result["items"]
  end

  def reject(path, body, status, **options)
    original = @row.reload.attributes
    assert_no_difference([ "Order.count", "Log.count", "MarketingEvent.count", "PassEntry.count" ]) do
      staff_request(path, body, status: status, **options)
    end
    assert_equal original, @row.reload.attributes
  end
end
