require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class MiniProgramAppointmentMaterialsTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include Devise::Test::IntegrationHelpers

  Materials = Appointments::Materials

  setup do
    prepare_appointments
    arrival_setup
    @service.update!(rules: @service.rules.merge("required_documents" => [ 1, 2 ]))
    @headers = auth
  end

  test "supply only missing items on the original request before or after acceptance, with separate consent" do
    arrange(@same, accept: false)
    first = review
    assert_nil first["assignee"]
    assert_equal [ 1, 2 ], first["missing"]
    assert_equal [ 2 ], first["pending"]
    consent(first, 2, true, status: :conflict)
    supply(first, id_number: "SAMPLE-NEW-1")
    assert_equal [ 1, true ], response.parsed_body.values_at("type", "saved")
    assert_equal "SAMPLE-NEW-1", @same.reload.id_number
    assert_equal "SPECIMEN-X234", @patient.reload.id_number
    assert_equal "invited", @row.reload.assignment["status"]
    supply(first, status: :conflict, insurance_number: "SAMPLE-OLD")
    second = review
    supply(second, status: :conflict, id_number: "SAMPLE-REPLACE")
    accept!
    supply(second, status: :conflict, insurance_number: "SAMPLE-OLD")
    third = review
    assert_equal({ "id" => @taker.id, "nickname" => @taker.nickname }, third["assignee"])
    consent(third, 2, true, status: :conflict)
    supply(third, insurance_number: "SAMPLE-NEW-2")
    assert_equal "consent", Materials.state(@row.reload)
    assert_equal "pending_confirmation", @row.status
    ready = review
    assert_equal [ [], [], false ], ready.values_at("missing", "authorized", "can_supply")
    consent(ready, 1, true, status: :conflict)
    consent(ready, 2, true)
    assert_equal [ 2, true ], response.parsed_body.values_at("type", "allowed")
    assert_equal "scheduled", @row.reload.status
    consent(ready, 2, true, status: :conflict)
    assert_equal [ 2 ], review["authorized"]
    consent(review, 2, false)
    assert_equal "pending_confirmation", @row.reload.status
    assert_equal [ 2 ], review["pending"]
    assert_equal 1, Log.where(action: "patient.grant").count
    assert_equal 1, Log.where(action: "patient.revoke").count
    assert_equal 1, Log.where(action: "appointment.invited").count
    assert_equal 1, MarketingEvent.where(kind: "checkout", number: @row.order_no, action: "settle").count
    refute_match(/SAMPLE-NEW|SPECIMEN|TEST-ONLY/, [ @row.details, @row.snapshot, Log.pluck(:details) ].to_json)
  end

  test "unconfirmed, absent, changed or stale checklist and disabled assignee cannot grant access" do
    @row = booked
    get endpoint("review"), headers: @headers
    assert_response :not_found
    checklist([ 1 ], [ 1 ])
    original = review
    checklist([ 1 ], [])
    consent(original, 1, true, status: :conflict)
    assert_nil review["assignee"]
    checklist([ 1 ], [ 1 ])
    consent(original, 1, true, status: :conflict)
    before = review
    @taker.update!(status: 3)
    consent(before, 1, true, status: :not_found)
    @taker.update!(status: 1)
    original = @row.reload.details
    @row.update_column(:details, original.deep_merge("materials" => { "progress" => "ready" }))
    get endpoint("review"), headers: @headers
    assert_response :conflict
    @row.update_column(:details, original.merge("location_revision" => 1))
    consent(before, 1, true, status: :not_found)
    assert_empty @row.reload.details.dig("materials", "authorized_documents")
  end

  test "the submitted proof is bound to the current app, patient, version and account, with an expiry" do
    arrange
    current = review
    other = @apps.last
    input = decision(current, 2, true)
    submit("consent", input, app: other)
    assert_response :unauthorized
    submit("consent", input, app: other, headers: auth(@buyer, other))
    assert_response :conflict
    [ [ @other, @apps.first ], [ @worker, other ] ].each do |owner, app|
      headers = auth(owner, app)
      get endpoint("review", app), headers: headers
      assert_response :not_found
      submit("consent", input, headers: headers, app: app)
      assert_response :not_found
    end
    [ { patient_id: @same.id }, { patient_version: 22 }, { confirmation: "wrong" },
      { version: @row.lock_version - 1 } ].each do |patch|
      submit("consent", input.merge(patch))
      assert_response :conflict
    end
    travel 21.minutes
    consent(current, 2, true, status: :conflict)
    consent(review, 2, true)
    assert_equal [ 2 ], review["authorized"]
  end

  test "two orders lose only the corrected item, and a stale consent cannot be reused" do
    rows = [ booked, booked(key: "later", at: @at + 6.hours) ]
    previous = rows.map do |row|
      @row = row
      checklist([ 1, 2 ], [ 1, 2 ])
      consent(review, 1, true)
      consent(review, 2, true)
      review
    end
    path = "/api/apps/wechat/#{@apps.first.appid}/patients/#{@patient.id}/documents"
    post path, params: { version: 0, id_number: "SAMPLE-REVISED" }, as: :json, headers: @headers
    assert_response :ok
    rows.each_with_index do |row, i|
      @row = row
      assert_equal [ [ 2 ], [ 1 ], [] ], review.values_at("authorized", "pending", "missing")
      consent(previous[i], 2, false, status: :conflict)
      assert_equal "pending_confirmation", row.reload.status
    end
    assert_equal 2, Log.where(action: "patient.invalidate").count
    post path, params: { version: 1, insurance_number: nil }, as: :json, headers: @headers
    assert_response :ok
    assert_equal [ [], [ 1, 2 ], [ 2 ] ], review.values_at("authorized", "pending", "missing")
    assert_equal 4, Log.where(action: "patient.invalidate").count
  end

  test "a failure recording consent rolls back the grant and order transition together" do
    arrange
    current = review
    callback = ->(log) { raise Patients::Denied if log.action == "patient.grant" }
    begin
      Log.set_callback(:create, :before, callback)
      consent(current, 2, true, status: :not_found)
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_equal "pending_confirmation", @row.reload.status
    assert_empty review["authorized"]
    assert_equal 0, Log.where(action: "appointment.ready").count
    consent(review, 2, true)
    assert_equal 1, Log.where(action: "appointment.ready").count
  end

  test "consent can be withdrawn during service but no access survives submission of completion" do
    arrange
    consent(review, 2, true)
    travel_to @at + 10.minutes
    confirmed(@row.reload)
    as_worker { assert_equal :started, verify(@row, read_code(@row)) }
    consent(review, 2, false)
    assert_equal "in_service", @row.reload.status
    current = review
    assert_equal [ 2 ], current["pending"]
    assert_not current["can_supply"]
    consent(current, 2, true)
    before = review
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload), feedback: "服务已结束") }
    get endpoint("review"), headers: @headers
    assert_response :not_found
    consent(before, 2, false, status: :not_found)
  end

  test "versions, explicit decisions and one filtered field are mandatory, no arbitrary query, body or upload" do
    arrange(@same)
    current = review
    get endpoint("review"), headers: @headers, params: { patient_id: @foreign.id }
    assert_response :bad_request
    get endpoint("review"), headers: @headers, env: { "RAW_POST_DATA" => "{}" }
    assert_response :bad_request
    [ { type: 1 }, { patient_id: nil }, { confirmation: nil }, { version: 0.0 }, { user_id: @buyer.id },
      { id_number: nil }, { id_number: " " }, { id_number: [], insurance_number: "SAMPLE" },
      { id_number: "SAMPLE", insurance_number: "SAMPLE" }, { id_number: "SAMPLE", allow: true } ].each do |bad|
      supply(current, status: :bad_request, **bad)
    end
    [ [ 2, "true" ], [ "2", true ], [ 3, false ], [ 1.0, true ] ].each do |type, allow|
      consent(current, type, allow, status: :bad_request)
    end
    submit("supply", selection(current).merge(id_number: " SPECIMEN-X234 "))
    assert_response :unprocessable_content
    refute_includes response.body, "SPECIMEN"
    assert_nil @same.reload.id_number
    assert_nil @same.insurance_number
    assert_empty @row.reload.details.dig("materials", "authorized_documents")
  end

  private

  def arrange(patient = @patient, accept: true)
    @values.merge!(patient_id: patient.id, patient_version: patient.lock_version)
    @row = booked(accept: accept)
    checklist([ 1, 2 ], [ 2 ])
  end

  def checklist(required, view)
    Materials.confirm!(@desk, @row.id, version: @row.reload.lock_version, required: required, to_view: view)
    @row.reload
  end

  def accept!
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    @row.reload
  end

  def auth(user = @buyer, app = @apps.first)
    binding = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding).fetch(:token)}" }
  end

  def endpoint(action, app = @apps.first)
    "/api/apps/wechat/#{app.appid}/appointments/#{@row.order_no}/materials/#{action}"
  end

  def review
    get endpoint("review"), headers: @headers
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    data = response.parsed_body
    assert_equal %w[assignee authorized can_supply confirmation missing number patient_id patient_version pending required version], data.keys.sort
    assert_equal [ @row.order_no, @row.reload.lock_version, @row.patient_id, @row.patient.reload.lock_version ],
      data.values_at("number", "version", "patient_id", "patient_version")
    assert_match(/\A[A-Za-z0-9_-]{1,8192}\z/, data["confirmation"])
    refute_match(/SAMPLE-|SPECIMEN|TEST-ONLY|1300000|票据|ticket|id_number|尾号/, response.body)
    data
  end

  def selection(data)
    data.slice("version", "patient_version", "patient_id", "confirmation").symbolize_keys
  end

  def decision(data, type, allow) = selection(data).merge(type: type, allow: allow)

  def submit(action, input, headers: @headers, app: @apps.first)
    post endpoint(action, app), headers: headers, params: input, as: :json
    refute_match(/SAMPLE-|SPECIMEN|TEST-ONLY|1300000|confirmation|ticket|id_number/, response.body)
    if response.successful?
      keys = %w[number patient_id patient_version type version] + [ action == "supply" ? "saved" : "allowed" ]
      assert_equal keys.sort, response.parsed_body.keys.sort
    end
  end

  def consent(data, type, allow, status: :ok)
    submit("consent", decision(data, type, allow))
    assert_response status
  end

  def supply(data, status: :ok, **fields)
    submit("supply", selection(data).merge(fields))
    assert_response status
  end
end
