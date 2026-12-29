require "test_helper"
require_relative "../support/mini_program_staff_orders"

class MiniProgramStaffMaterialsTest < ActionDispatch::IntegrationTest
  include MiniProgramStaffOrders

  setup do
    prepare_staff
    @service.update!(rules: @service.rules.merge("required_documents" => [ 1, 2 ]))
    staff_booking
  end

  test "the assignment and an actual checklist are mandatory, stored-only items are never offered" do
    status_page(:not_found)
    fetch_item(1, :not_found)
    accept_staff_order
    assert_equal summary(false), status_page
    confirm([ 2 ])
    assert_equal summary(true, pending: [ 2 ]), status_page
    fetch_item(1, :not_found)
    fetch_item(2, :not_found)
    consent(2, true)
    assert_equal summary(true, authorized: [ 2 ]), status_page
    assert_empty reads
    fetch_item(1, :not_found)
    snapshot = @row.reload.attributes
    fetch_item(2)
    assert_equal snapshot, @row.reload.attributes
    log = reads.sole
    assert_equal [ @worker.id, @patient.id, "user", "patients" ], [ log.actor_id, log.target_id, log.source, log.category ]
    assert_equal [ @row.id, 2, "fulfill" ], log.details.values_at("order_id", "document_type", "cause")
    refute_sensitive([ Log.pluck(:details), @row.details, @row.snapshot ].to_json)
    confirm([])
    assert_equal summary(true), status_page
    confirm([ 2 ])
    assert_equal summary(true, pending: [ 2 ]), status_page
    fetch_item(2, :not_found)
    assert_equal 1, reads.count
  end

  test "two separate grants remain independent across revocation, document correction and restoration" do
    prepare_materials
    original = version
    assert_equal summary(true, authorized: [ 1, 2 ]), status_page
    fetch_item(1)
    fetch_item(2)
    consent(1, false)
    fetch_item(1, :conflict, revision: original)
    fetch_item(1, :not_found)
    assert_equal summary(true, authorized: [ 2 ], pending: [ 1 ]), status_page
    fetch_item(2)
    consent(1, true)
    before = version
    saved = @patient.reload.insurance_number
    [ "SAMPLE-REVISED", saved ].each do |value|
      post staff_path("patients/#{@patient.id}/documents", @apps.first), params: { version: @patient.reload.lock_version,
        insurance_number: value }, headers: @buyer_headers, as: :json
      assert_response :ok
      refute_sensitive(response.body)
      fetch_item(2, :conflict, revision: before)
      fetch_item(2, :not_found)
      fetch_item(1)
      assert_equal summary(true, authorized: [ 1 ], pending: [ 2 ]), status_page
    end
    assert_equal 5, reads.count
    assert_equal 1, Log.where(action: "patient.invalidate").count
  end

  test "current assignee, exact round, app, device role and both active accounts are required" do
    prepare_materials
    other = UserApp.for_app(@apps.first).find_by!(user: @other)
    Taker.create!(area: @area, user: @other, name: "样本丙", nickname: "小丙", phone: "13000000111", status: 1)
    foreign = switch(token_for(other), app: @apps.first)
    fetch_item(1, :not_found, headers: foreign, app: @apps.first)
    fetch_item(1, :unauthorized, headers: {})
    fetch_item(1, :unauthorized, app: @apps.first)
    fetch_item(1, :conflict, headers: @buyer_headers, app: @apps.first)
    fetch_item(1, :conflict, headers: @headers.except("X-Role-Version"))
    fetch_item(1, :conflict, headers: headers_for(token_for(@binding)).merge(@headers.slice("X-Role-Version")))
    invalid_round = path.sub(attempt, attempt.tr("0123456789", "1234567890"))
    fetch_item(1, :not_found, route: invalid_round)
    switch(@token, "user")
    fetch_item(1, :conflict)
    @headers = switch(@token)
    @taker.update!(status: 4)
    fetch_item(1)
    @taker.update!(status: 3)
    status_page(:conflict)
    fetch_item(1, :conflict)
    @taker.update!(status: 1)
    fetch_item(1, :conflict)
    @headers = switch(@token)
    @buyer.update!(status: "disabled")
    fetch_item(1, :not_found)
    @buyer.update!(status: "active")
    @patient.update_column(:deleted_at, Time.current)
    fetch_item(1, :not_found)
    assert_equal 1, reads.count
  end

  test "stale location, patient, revision, assignment and unverified payment fail closed" do
    prepare_materials
    data = @row.reload.details
    @row.update_column(:details, data.merge("location_revision" => 99))
    status_page(:not_found)
    fetch_item(2, :not_found)
    @row.update_columns(details: data, patient_id: @same.id)
    fetch_item(1, :not_found)
    @row.update_columns(patient_id: @patient.id, details: data.deep_merge("materials" => { "assignment" => [] }))
    assert_equal summary(true, pending: [ 1, 2 ]), status_page
    fetch_item(1, :not_found)
    @row.update_column(:details, data.deep_merge("materials" => { "revisions" => { "2" => 999 } }))
    assert_equal summary(true, authorized: [ 1 ], pending: [ 2 ]), status_page
    fetch_item(2, :not_found)
    @row.update_column(:details, data.deep_merge("materials" => { "view_documents" => [ 1 ] }))
    fetch_item(2, :not_found)
    @row.update_columns(details: data, payment: @row.payment.merge("issue" => "unknown"))
    status_page(:not_found)
    fetch_item(1, :not_found)
    assert_empty reads
  end

  test "approved exit ends access immediately, a pending request does not transfer it" do
    prepare_materials
    session = MiniProgramRole::StaffSession.new(app: @program, token: @token, role_version: @headers.fetch("X-Role-Version"))
    Appointments::Change.exit!(session, @row.id, version: version, attempt: attempt, reason: "需另行安排")
    fetch_item(2)
    original = path
    Appointments::Change.resolve!(@desk, @row.id, version: version, operation: "approve", note: "确认退出")
    fetch_item(2, :not_found, route: original)
    assert_equal 1, reads.count
  end

  test "a manual handover closes access even while the order is still in service" do
    start_service
    fetch_item(1)
    Appointments::Change.resolve!(@desk, @row.id, version: version, operation: "handover", note: "已安排交接")
    assert_equal "in_service", @row.reload.status
    status_page(:not_found)
    fetch_item(1, :not_found)
    assert_equal 1, reads.count
  end

  test "revocation during service overrides old progress and pending completion closes every item" do
    start_service
    consent(1, false)
    assert_equal summary(true, authorized: [ 2 ], pending: [ 1 ]), status_page
    fetch_item(1, :not_found)
    fetch_item(2)
    consent(1, true)
    fetch_item(1)
    travel 61.minutes
    staff_request("#{assignment}/completion", { version: version, feedback: nil })
    assert_equal "pending_completion", @row.reload.status
    assert_nil @row.completed_at
    status_page(:not_found)
    fetch_item(1, :not_found)
    fetch_item(2, :not_found)
    assert_equal 2, reads.count
  end

  test "reject malformed, implicit, duplicate or demo reads, with no unlogged value on audit failure" do
    old = ENV["STARTER_DEMO_MODE"]
    prepare_materials
    [ "", "?version=-1", "?version=01", "?version=1&version=2", "?version=9007199254740992", "?version=1&type=1" ].each do |extra|
      staff_request(path + extra, status: :bad_request)
    end
    [ { version: "1" }, { type: 1.0 }, { type: "1" }, { type: nil }, { type: 0 }, { type: 3 },
      { user_id: @buyer.id }, { patient_id: @patient.id }, { allow: true }, { attempt_no: attempt } ].each do |bad|
      staff_request("#{path}/read", { version: version, type: 1 }.merge(bad), status: :bad_request)
    end
    body = { version: version, type: 1 }
    post staff_path("#{path}/read"), headers: @headers, params: body
    assert_response :bad_request
    post staff_path("#{path}/read"), headers: @headers.merge("CONTENT_TYPE" => "application/json"), params: body.to_json.sub("{", '{"type":2,')
    assert_response :bad_request
    post staff_path("#{path}/read"), headers: @headers, as: :json, params: body.merge(value: "虚构隐私")
    assert_response :bad_request
    assert_equal "[FILTERED]", request.filtered_parameters["value"]
    callback = ->(event) { raise Catalog::Error, "虚构隐私" if event.action == "patient.read" }
    begin
      Log.set_callback(:create, :before, callback)
      fetch_item(1, :conflict)
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    ENV["STARTER_DEMO_MODE"] = "1"
    fetch_item(2, :unprocessable_content)
    assert_empty reads
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  private

  def path = "#{assignment}/materials"
  def reads = Log.where(action: "patient.read")

  def prepare_materials
    accept_staff_order
    confirm([ 1, 2 ])
    consent(1, true)
    consent(2, true)
  end

  def confirm(view)
    Appointments::Materials.confirm!(@desk, @row.id, version: version, required: [ 1, 2 ], to_view: view)
    @row.reload
  end

  # Exercise the existing buyer flow rather than bypassing its review ticket.
  def consent(type, allow)
    base = staff_path("appointments/#{@row.order_no}/materials", @apps.first)
    get "#{base}/review", headers: @buyer_headers
    assert_response :ok
    data = response.parsed_body.slice("confirmation", "patient_id", "patient_version", "version")
    post "#{base}/consent", headers: @buyer_headers, params: data.merge("type" => type, "allow" => allow), as: :json
    assert_response :ok
    @row.reload
  end

  def summary(confirmed, authorized: [], pending: [])
    { "number" => @row.order_no, "attempt_no" => attempt, "version" => version, "confirmed" => confirmed,
      "authorized" => authorized, "pending" => pending }
  end

  def status_page(status = :ok)
    result = staff_request("#{path}?version=#{version}", status: status)
    refute_sensitive(response.body)
    result
  end

  def refute_sensitive(text)
    refute_match(/SPECIMEN|TEST-ONLY|SAMPLE-REVISED|虚构隐私|尾号|id_number|insurance_number/, text)
  end

  def fetch_item(type, status = :ok, revision: version, headers: @headers, app: @program, route: path)
    post staff_path("#{route}/read", app), params: { version: revision, type: type }, headers: headers, as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    return refute_sensitive(response.body) unless status == :ok
    data = response.parsed_body
    assert_equal %w[attempt_no number type value version], data.keys.sort
    assert_equal [ @row.order_no, attempt, revision, type ], data.values_at("number", "attempt_no", "version", "type")
    assert data["value"] == @patient.reload.public_send(Patient::DOCUMENTS.fetch(type))
  end

  def start_service
    prepare_materials
    travel_to @at + 1.minute
    upload = { version: version, note: "样本到场", location: { lat: 30, lng: 120 }, missing: [], reason: nil, place: nil }
    post staff_path("#{assignment}/arrival"), headers: @headers, params: { payload: upload.to_json, photo: fixture_file_upload("cover.jpg", "image/jpeg") }
    assert_response :ok
    code = staff_request("appointments/#{@row.order_no}/start_code", { version: version, arrived: true },
      app: @apps.first, headers: @buyer_headers).fetch("code")
    staff_request("#{assignment}/start", { version: version, code: code })
    assert_equal "in_service", @row.reload.status
  end
end
