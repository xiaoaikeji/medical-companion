require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service mini_program_staff_orders].each { |name| require_relative "../support/#{name}" }

class MiniProgramAppointmentContactsTest < ActionDispatch::IntegrationTest
  include AppointmentService
  include MiniProgramStaffOrders

  Notice = Appointments::InvitationNotice
  Change = Appointments::Change
  Event = Appointments::ContactChange::EVENT

  setup do
    @values.merge!(service_version: @service.lock_version, contact: { name: "沈溪", phone: "000001234" })
    @program = @apps.last
    @buyer_headers = headers_for(token_for(@identity))
    @headers = switch(token_for(UserApp.for_app(@program).find_by!(user: @worker)))
  end

  test "paid original before assignment supports partial edits and a masked read after an uncertain result" do
    @row = submit
    reject_unavailable
    start(@row)
    reject_unavailable
    notify(@row, data(@row))
    assert_response :success
    original = @row.reload.attributes
    patient = @patient.reload.attributes
    initial = read_contact
    assert_equal [ "沈溪", "1234", "" ], initial.values_at("name", "phone_tail", "remark")
    assert_equal original, @row.reload.attributes
    payload = { version: version, contact: { name: " 许桐 ", phone: "+00 (000) 000-4269" }, remark: " 请提前五分钟联系 " }
    saved = write_contact(payload)
    assert_equal [ "许桐", "4269", "请提前五分钟联系" ], saved.values_at("name", "phone_tail", "remark")
    assert_equal saved, read_contact
    assert_equal saved, read_contact(app: @apps.last, headers: buyer_auth(@buyer, @apps.last))
    write_contact(payload, status: :conflict)
    write_contact(payload.merge(version: version), status: :conflict)
    assert_equal 1, events.count
    assert_equal [ "许桐", "0012", "请提前五分钟联系" ],
      write_contact({ version: version, contact: { phone: "00012" } }).values_at("name", "phone_tail", "remark")
    assert_equal [ "程琳", "0012", "请提前五分钟联系" ],
      write_contact({ version: version, contact: { name: "程琳" } }).values_at("name", "phone_tail", "remark")
    assert_equal "", write_contact({ version: version, remark: "" })["remark"]
    assert_equal "", read_contact["remark"]
    assert_equal original.except("details", "lock_version", "updated_at"), @row.reload.attributes.except("details", "lock_version", "updated_at")
    assert_equal original["details"], @row.details.except("contact_history")
    assert_equal patient, @patient.reload.attributes
    assert_equal [ "许桐", "许桐", "程琳", "程琳" ], @row.details.fetch("contact_history").map { |item| item.dig("contact", "name") }
    assert_equal (initial["version"] + 1..version).to_a, events.order(:id).map { |event| event.details.fetch("version") }
    events.each do |event|
      assert_equal [ "user", "User", @buyer.id, [ "version" ] ], [ event.source, event.actor_type, event.actor_id, event.details.keys ]
      assert_nil Notice.publish(event.id)
    end
  end

  test "a covered coupon is reconciled and invitation details stay private until acceptance" do
    staff_booking
    original = @row.attributes
    assert_equal "covered", @row.payment_status
    assert_equal "0000", read_contact["phone_tail"]
    write_contact({ version: version, contact: { name: "周恬", phone: "000006789" }, remark: "可在下午联系" })
    event = events.sole
    assert_nil Notice.publish(event.id)
    assert_equal [ "version" ], event.details.keys
    refute_match(/周恬|000006789|可在下午联系|contact|remark/, staff_request(invitation).to_json)
    refute_match(/周恬|000006789|可在下午联系|contact|remark/, staff_request("staff/invitations").to_json)
    staff_request(assignment, status: :not_found)
    accept_staff_order
    assert_nil Notice.publish(event.id)
    assert_equal original["details"]["contact"], @row.reload.details["contact"]
    assert_equal({ "name" => "周恬", "phone" => "000006789" }, staff_request(assignment)["contact"])
    assert_equal "可在下午联系", staff_request(assignment)["remark"]
    refute_match(/周恬|000006789|可在下午联系|contact|remark/, staff_request("staff/appointments").to_json)
    write_contact({ version: version, remark: "  " })
    refute staff_request(assignment).key?("remark")
  end

  test "editing an accepted appointment never changes an emergency contact or the original snapshot" do
    @service.update!(rules: @service.rules.merge("emergency_contact_required" => true))
    @values[:emergency_contact] = { name: "梁远", phone: "000023410" }
    staff_booking
    accept_staff_order
    original = @row.reload.details
    assert_equal @values[:emergency_contact].stringify_keys, original["emergency_contact"]
    write_contact({ version: version, contact: { name: "邱云", phone: "000023420" }, remark: "接通后请稍等" })
    assert_equal original, @row.reload.details.except("contact_history")
    read_contact
    refute_match(/梁远|000023410|000023420/, response.body)
    staff_request(assignment)
    refute_match(/梁远|000023410/, response.body)
    assert_includes response.body, "000023420"
  end

  test "card stays held and the current worker alone can see a new remark" do
    card = pass_card
    staff_booking(card: card)
    accept_staff_order
    snapshot = card.reload.attributes
    entry = card.pass_entries.sole
    refute staff_request(assignment).key?("remark")
    write_contact({ version: version, remark: "联系时请讲慢一点" })
    event = events.sole
    assert_equal :pending, Notice.publish(event.id)
    assert_nil Notice.publish(event.id, true)
    assert_equal "联系时请讲慢一点", staff_request(assignment)["remark"]
    assert_equal snapshot, card.reload.attributes
    assert_equal "held", entry.reload.state
    @taker.update!(status: 4)
    assert_equal :pending, Notice.publish(event.id)
    assert_equal "联系时请讲慢一点", staff_request(assignment)["remark"]
    @taker.update!(status: 3)
    assert_nil Notice.publish(event.id)
    staff_request(assignment, status: :conflict)
    entry.update_column(:state, "confirmed")
    reject_unavailable
  end

  test "stale contact events expire on replacement and the next assignee sees the latest contact only after acceptance" do
    staff_booking
    accept_staff_order
    old = assignment
    write_contact({ version: version, contact: { name: "方南", phone: "000000031" }, remark: "请先发消息" })
    event = events.sole
    propose_replacement
    body = { version: version, remark: "原页面填写" }
    apply_replacement
    assert_nil Notice.publish(event.id)
    write_contact(body, status: :conflict)
    staff_request(old, status: :not_found)
    @headers = switch(token_for(UserApp.create!(app: @program, user: @other, openid: SecureRandom.hex)))
    refute_match(/方南|000000031|请先发消息|contact|remark/, staff_request(invitation).to_json)
    accept_staff_order
    assert_equal({ "name" => "方南", "phone" => "000000031" }, staff_request(assignment)["contact"])
    assert_equal "请先发消息", staff_request(assignment)["remark"]
    assert_nil Notice.publish(event.id)
  end

  test "before start remains open after arrival but the start invalidates reads, writes and pending notices" do
    staff_booking
    accept_staff_order
    travel_to @at + 10.minutes
    staff_request("#{assignment}/arrival", { version: version, note: "已到门诊", location: nil,
      missing: %w[location photo], reason: "室内定位受限，医院禁止拍照", place: "门诊服务台" })
    handle(@row.reload, "approve", arrived_at: Time.zone.iso8601(@row.fulfillment.fetch("submitted_at")))
    write_contact({ version: version, remark: "请先打电话" })
    event = events.sole
    code = staff_request("appointments/#{@row.order_no}/start_code", { version: version, arrived: true }, app: @apps.first, headers: @buyer_headers)["code"]
    staff_request("#{assignment}/start", { version: version, code: code })
    assert_equal "in_service", @row.reload.status
    reject_unavailable
    assert_nil Notice.publish(event.id)
    assert_equal "请先打电话", staff_request(assignment)["remark"]
  end

  test "only a current buyer can read or change the original and demo submissions are blocked" do
    staff_booking
    original = @row.attributes
    body = { version: version, remark: "请在下午联系" }
    [ [ {}, :unauthorized ], [ @headers, :unauthorized ], [ buyer_auth(@other), :not_found ] ].each do |headers, status|
      read_contact(headers: headers, status: status)
      write_contact(body, status: status, headers: headers)
    end
    read_contact(headers: @headers, app: @program, status: :conflict)
    write_contact(body, headers: @headers, app: @program, status: :conflict)
    read_contact(headers: @buyer_headers.merge("X-Role-Version" => "0" * 64), status: :conflict)
    write_contact(body, headers: @buyer_headers.merge("X-Role-Version" => "0" * 64), status: :conflict)
    old = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "1"
    assert_equal "demo_submission_blocked", write_contact(body, status: :unprocessable_content)["code"]
    ENV["STARTER_DEMO_MODE"] = old
    @buyer.update!(status: "disabled")
    read_contact(status: :forbidden)
    write_contact(body, status: :forbidden)
    @buyer.update!(status: "active")
    read_contact(status: :unauthorized)
    write_contact(body, status: :unauthorized)
    @buyer_headers = buyer_auth(@buyer)
    @patient.update_column(:deleted_at, Time.current)
    read_contact(status: :not_found)
    write_contact(body, status: :not_found)
    assert_equal original, @row.reload.attributes
    assert_empty events
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "strict JSON accepts only the editable subset and no identity document or phone in a remark" do
    staff_booking
    original = @row.attributes
    payloads = [ {}, { contact: {} }, { contact: [] }, { contact: nil }, { contact: { phone: nil } }, { remark: nil },
      { contact: { name: " " } }, { contact: { phone: "" } }, { remark: "甲" * 301 }, { contact: { name: "乙" * 101 } },
      { contact: { phone: "1+2345" } }, { contact: { phone: "1234" } }, { contact: { phone: "8" * 16 } },
      { contact: { phone: "0000" + " " * 26 + "0" } }, { remark: 1 }, { contact: { name: "甲\0乙" } },
      { remark: "门口\0" }, { contact: { phone: "0000\0" } }, { remark: "证件 specimen-x234" },
      { remark: "T E S T   only 91" }, { contact: { name: "ＳＰＥＣＩＭＥＮ Ｘ２３４" } },
      { remark: "电话 1 (234)-5" }, { remark: "联系０１２３４" }, { remark: "1234 56-7890_1234567X" },
      { remark: "证件 11100020000101000X" }, { contact: { name: "11100020000101000X" } },
      { contact: { phone: "12345", id_number: "111" } }, { contact: { name: nil } },
      { contact: { phone: 12345 } }, { contact: { name: [] } } ]
    %w[address hospital_id patient_id patient_version service_id emergency_contact status contact_history id_number].each do |key|
      payloads << { key => "其他", remark: "好的" }
    end
    [ nil, -1, true, 1.0, 2**53, "1" ].each { |v| payloads << { version: v, remark: "请联系" } }
    payloads.each do |fields|
      assert_equal "invalid_contact", write_contact({ version: original["lock_version"] }.merge(fields), status: :bad_request)["code"]
    end
    endpoint = staff_path(resource, @apps.first)
    post endpoint, headers: @buyer_headers, params: { version: version, remark: "消息" }
    assert_response :bad_request
    get "#{endpoint}?name=extra", headers: @buyer_headers
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
    post "#{endpoint}?extra=true", headers: @buyer_headers, params: { version: version, remark: "消息" }, as: :json
    assert_response :bad_request
    post endpoint, headers: @buyer_headers.merge("Content-Type" => "application/json"),
      params: %({"version":#{version},"contact":{"name":"甲","name":"乙"}})
    assert_response :bad_request
    assert_equal original, @row.reload.attributes
    assert_empty events
    allowed = write_contact({ version: version, contact: { name: "乙" * 100, phone: "+00 (000) 000-000-0000" }, remark: "甲" * 300 })
    assert_equal [ 100, "0000", 300 ], [ allowed["name"].size, allowed["phone_tail"], allowed["remark"].size ]
  end

  test "missing or contradictory settlement evidence, an open refund or a supplement blocks contact changes" do
    staff_booking
    original = @row.attributes
    [ { payment: {} }, { payment: { "covered_at" => "n/a" } }, { payment: @row.payment.merge("prepay_outcome" => "in_flight") },
      { payment: @row.payment.merge("issue" => "cash") }, { paid_at: Time.current }, { refund_status: "processing" },
      { details: @row.details.merge("fulfillment" => { "started_at" => Time.current.iso8601(6) }) } ].each do |attributes|
      @row.update_columns(attributes)
      reject_unavailable
      @row.update_columns(original.slice(*attributes.keys.map(&:to_s)))
    end
    @row.update_column(:details, @row.details.merge("kind" => "overtime"))
    read_contact(status: :not_found)
    write_contact({ version: version, remark: "请联系" }, status: :not_found)
    @row.update_column(:details, original["details"])
    event = MarketingEvent.find_by!(number: @row.order_no, kind: "checkout", action: "settle")
    MarketingEvent.where(id: event.id).update_all(result: event.result.merge("paid" => false))
    reject_unavailable
    assert_empty events
  end

  test "invalid history cannot fall back to original or disclose a foreign update" do
    staff_booking
    accept_staff_order
    fake = { "contact" => { "name" => "错单", "phone" => "00000" }, "user_id" => @other.id, "version" => version, "remark" => "错误记录" }
    @row.update_column(:details, @row.details.merge("contact_history" => [ fake ]))
    reject_unavailable
    staff_request(assignment, status: :conflict)
    refute_match(/错单|错误记录/, response.body)
  end

  test "cash settlement cannot be inferred from the displayed amount or state" do
    @row = submit
    start(@row)
    notify(@row, data(@row))
    assert_response :success
    payment = @row.reload.payment
    [ payment.except("paid_at"), payment.merge("paid_cents" => @row.paid - 1), payment.merge("issue" => "cash") ].each do |fake|
      @row.update_column(:payment, fake)
      reject_unavailable
    end
    assert_empty events
  end

  test "no disclosure in request or event logs, no overwrite of origin or history and no stale notice" do
    staff_booking
    accept_staff_order
    original = @row.reload.details.deep_dup
    logged = []
    ActiveSupport::Notifications.subscribed(->(event) { logged << event.payload[:params] }, "start_processing.action_controller") do
      write_contact({ version: version, contact: { name: "清荷", phone: "000000017" }, remark: "想提前会合" })
    end
    [ logged.sole, request.filtered_parameters ].each do |entry|
      assert_equal [ "[FILTERED]", "[FILTERED]" ], entry.values_at("contact", "remark")
    end
    event = events.sole
    assert_equal %w[attempt_no taker_id version], event.details.keys.sort
    refute_match(/清荷|000000017|想提前会合/, event.details.to_json)
    assert_equal :pending, Notice.publish(event.id)
    assert_equal :pending, Notice.publish(event.id)
    write_contact({ version: version, remark: "家属会先到场" })
    assert_nil Notice.publish(event.id)
    assert_equal :pending, Notice.publish(events.order(:id).last.id)
    first = @row.reload.details
    assert_equal original, first.except("contact_history")
    [ { "contact" => { "name" => "新名", "phone" => "00000" } }, { "remark" => "静默覆盖" },
      { "contact_history" => first.fetch("contact_history").drop(1) } ].each do |fields|
      assert_raises(ActiveRecord::RecordInvalid) { @row.update!(details: first.merge(fields)) }
      assert_equal first, @row.reload.details
    end
  end

  test "one verified destination sees only a generic reminder even on duplicate execution" do
    staff_booking
    accept_staff_order
    write_contact({ version: version, contact: { name: "林溪", phone: "000031072" }, remark: "已在大厅等候" })
    event = events.sole
    targets = []
    destination = UserApp.for_app(@program).find_by!(user: @worker).id
    original = Notice.method(:verified_target)
    Notice.define_singleton_method(:verified_target) do |row, recipient|
      targets << [ row.id, recipient ]
      { channel_type: "wechat_official_account", channel_key: "local_only", user_app_id: destination }
    end
    2.times { Notice.publish(event.id) }
    assert_equal [ [ @row.id, [ :taker, @worker.id ] ] ] * 2, targets
    message = Notification.where(subject: @row, event: Event).sole
    assert_equal "pending", message.status
    refute_match(/林溪|000031072|已在大厅等候|#{@row.order_no}/, message.payload.to_json)
    @buyer.update!(status: "disabled")
    assert_nil Notice.publish(event.id)
    assert_equal 2, targets.size
  ensure
    if original
      Notice.define_singleton_method(:verified_target, original)
      Notice.singleton_class.send(:private, :verified_target)
    end
  end

  test "audit failure rolls back order, version, event and any queued reminder" do
    staff_booking
    accept_staff_order
    before = @row.reload.attributes
    original = Log.method(:record!)
    Log.define_singleton_method(:record!) do |**options|
      result = original.call(**options)
      raise ActiveRecord::RecordInvalid, result if options[:action] == Event
      result
    end
    write_contact({ version: version, remark: "请联系" }, status: :conflict)
    assert_equal before, @row.reload.attributes
    assert_empty events
  ensure
    Log.define_singleton_method(:record!, original) if original
  end

  private

  def propose_replacement
    person = Taker.create!(area: @area, user: @other, name: "韩宁", nickname: "小韩", status: 1, phone: "13000000999", profile: @taker.profile)
    Change.request!(@a, @row.id, version: version, kind: "replace", reason: "希望换更熟悉院区的人员")
    ticket = Change.options(@desk, @row.id, version: version, at: @at).sole.ticket
    Change.propose!(@desk, @row.id, version: version, ticket: ticket)
    assert_equal person.id, Change.receive!(@a, @row.id, version: version)[:taker_id]
  end

  def apply_replacement
    Change.respond!(@a, @row.id, version: version, decision: :agree, confirmed_duplicates: [])
    assert_equal "invited", @row.reload.assignment["status"]
  end

  def events = Log.where(action: Event, target_type: "Order", target_id: @row.id)
  def buyer_auth(user, app = @apps.first) = headers_for(token_for(UserApp.for_app(app).find_by!(user: user)))
  def resource = "appointments/#{@row.order_no}/contact"

  def read_contact(status: :ok, headers: @buyer_headers, app: @apps.first)
    get staff_path(resource, app), headers: headers
    check_response(status)
  end

  def write_contact(body, status: :ok, headers: @buyer_headers, app: @apps.first)
    post staff_path(resource, app), params: body, headers: headers, as: :json
    result = check_response(status)
    assert_equal body.fetch(:version) + 1, result.fetch("version") if status == :ok
    result
  end

  def check_response(status)
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    if status == :ok
      result = response.parsed_body
      assert_equal %w[name number phone_tail remark version], result.keys.sort
      assert_equal [ @row.order_no, version ], result.values_at("number", "version")
      assert_match(/\A\d{4}\z/, result.fetch("phone_tail"))
      result
    elsif status == :not_found
      assert_empty response.body
    else
      response.parsed_body
    end
  end

  def reject_unavailable
    original = @row.reload.attributes
    assert_equal "contact_unavailable", read_contact(status: :conflict)["code"]
    assert_equal "contact_unavailable", write_contact({ version: version, remark: "请先联系" }, status: :conflict)["code"]
    assert_equal original, @row.reload.attributes
  end
end
