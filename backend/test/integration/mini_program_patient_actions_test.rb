require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"

class MiniProgramPatientActionsTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    prepare_appointments
    @headers = auth
    @archive = Patient.create!(user: @buyer, name: "旧档", relationship: "本人", deleted_at: 1.day.ago,
      phone: "13000001234", id_number: "TEST-SECRET-4321")
  end

  test "archived directory is paginated by account without fetching phone or document values" do
    20.times { |i| Patient.create!(user: @buyer, name: "旧档#{i}", deleted_at: 1.day.ago) }
    @foreign.update!(deleted_at: Time.current)
    assert_no_queries_match(/SELECT "patients"\.\*|id_number|insurance_number|"phone"/i) do
      get base + "/archived", headers: @headers
    end
    assert_response :ok
    result = response.parsed_body
    assert_equal 20, result["items"].size
    assert_equal result["items"].last["id"], result["next_before_id"]
    assert_equal Patient.archived.where(user: @buyer).order(id: :desc).limit(20).pluck(:id), result["items"].pluck("id")
    get base + "/archived", params: { before_id: result["next_before_id"] }, headers: @headers
    assert_response :ok
    assert_nil response.parsed_body["next_before_id"]
    assert_equal({ "id" => @archive.id, "version" => 0, "name" => @archive.name, "relationship" => "本人",
      "archived_at" => @archive.deleted_at.utc.iso8601(3) }, response.parsed_body["items"].sole)
    assert_includes response.headers["Cache-Control"], "no-store"
    [ { user_id: @other.id }, { before_id: "0" } ].each do |query|
      get base + "/archived", params: query, headers: @headers
      assert_response :bad_request
    end
  end

  test "archive is blocked by unfinished orders and never takes unknown benefit bindings as clearance" do
    order = record
    args = { version: 0, reason: "unused" }
    assert_no_difference("Log.where(action: 'patient.archive').count") do
      submit(@patient, "archive", args)
      assert_response :unprocessable_content
      assert_match(/未完成订单/, response.parsed_body["message"])
      order.update!(status: "cancelled", payment_status: "closed")
      submit(@patient, "archive", args)
      assert_response :conflict
      assert_equal "patient_dependencies_unverified", response.parsed_body["code"]
      submit(@patient, "archive", args.merge(version: 9))
      assert_response :conflict
      assert_equal "patient_changed", response.parsed_body["code"]
      assert_nil @patient.reload.deleted_at
      assert_equal @patient.id, order.reload.patient_id
    end
    [ args.except(:version), args.merge(reason: "needed"), args.merge(version: "0"), args.merge(deleted_at: nil),
      args.merge(user_id: @other.id), args.merge(confirmed: true) ].each do |bad|
      submit(@patient, "archive", bad)
      assert_response :bad_request
    end
  end

  test "restoration rechecks limit, duplicate identity, current self and version before recording once" do
    @same.update!(relationship: "本人")
    args = { version: 0, reason: "needed" }
    @settings.update!(settings: @settings.settings.merge("patient_limit" => 2))
    submit(@archive, "restore", args)
    assert_response :unprocessable_content
    assert_match(/上限/, response.parsed_body["message"])
    @settings.update!(settings: @settings.settings.merge("patient_limit" => 3))
    @same.update!(id_number: @archive.id_number)
    submit(@archive, "restore", args)
    assert_response :unprocessable_content
    assert_match(/已绑定/, response.parsed_body["message"])
    @same.update!(id_number: nil)
    submit(@archive, "restore", args)
    assert_response :conflict
    assert_equal "patient_confirmation_required", response.parsed_body["code"]
    assert_equal %w[code message], response.parsed_body.keys.sort
    old = [ @same.id, @same.lock_version ]
    @same.update!(name: "另一位")
    submit(@archive, "restore", args.merge(replace_self: old))
    assert_response :conflict
    assert_equal "本人", @same.reload.relationship
    assert_predicate @archive.reload, :deleted_at?
    confirmed = args.merge(replace_self: [ @same.id, @same.lock_version ])
    submit(@archive, "restore", confirmed.merge(version: 1))
    assert_response :conflict
    assert_equal "patient_changed", response.parsed_body["code"]
    submit(@archive, "restore", confirmed, app: @apps.last, headers: auth(@buyer, @apps.last))
    assert_response :ok
    assert_equal({ "id" => @archive.id, "version" => 1 }, response.parsed_body)
    assert_nil @same.reload.relationship
    assert_nil @archive.reload.deleted_at
    assert_equal "TEST-SECRET-4321", @archive.id_number
    submit(@archive, "restore", confirmed)
    assert_response :not_found
    log = Log.where(action: "patient.restore").sole
    assert_equal [ @buyer.id, @archive.id, "needed" ], [ log.actor_id, log.target_id, log.details["cause"] ]
    assert_equal 1, Log.where(action: "patient.unmark").count
  end

  test "saved item types only, per-field correction, normalization, explicit removal and fresh readback" do
    get endpoint(@patient, "documents"), headers: @headers
    assert_response :ok
    assert_equal({ "id" => @patient.id, "version" => 0, "saved" => [ 1, 2 ] }, response.parsed_body)
    assert_includes response.headers["Cache-Control"], "no-store"
    submit(@same, "documents", { version: 0, id_number: " SPECIMEN-X234 " })
    assert_response :unprocessable_content
    refute_includes response.body, "X234"
    submit(@same, "documents", { version: 0, id_number: " SPECIMEN-105x " })
    assert_response :ok
    assert_equal({ "id" => @same.id, "version" => 1, "saved" => [ 1 ] }, response.parsed_body)
    assert_equal "SPECIMEN-105X", @same.reload.id_number
    refute_includes @same.ciphertext_for(:id_number), "SPECIMEN"
    submit(@same, "documents", { version: 0, id_number: nil })
    assert_response :conflict
    submit(@same, "documents", { version: 1, insurance_number: @patient.insurance_number })
    assert_response :ok
    assert_equal [ 1, 2 ], response.parsed_body["saved"]
    submit(@same, "documents", { version: 2, id_number: nil })
    assert_response :ok
    assert_equal [ 2 ], response.parsed_body["saved"]
    assert_nil @same.reload.id_number
    assert_equal @patient.insurance_number, @same.insurance_number
    get endpoint(@same, "documents"), headers: @headers
    assert_equal({ "id" => @same.id, "version" => 3, "saved" => [ 2 ] }, response.parsed_body)
    refute_match(/SPECIMEN|TEST-ONLY|105X|X234|1300000/, [ response.body, Log.pluck(:details) ].to_json)
    assert_equal 0, Log.where(action: "patient.read").count
  end

  test "strict JSON rejects duplicate, blank and unknown fields, query strings and unconfirmed restores" do
    [ {}, { insurance_number: 1 }, { id_number: false }, { id_number: [ nil ] }, { id_number: " " },
      { id_number: "x\n" }, { id_number: "x" * 33 }, { id_number: nil, insurance_number: nil },
      { id_number: nil, allow: true }, { id_number: nil, patient_id: @same.id } ].each do |bad|
      submit(@patient, "documents", bad.merge(version: 0))
      assert_response :bad_request
    end
    get endpoint(@patient, "documents") + "?reveal=1", headers: @headers
    assert_response :bad_request
    post endpoint(@patient, "documents"), params: '{"version":0,"id_number":"TEST","id_number":null}',
      headers: @headers.merge("CONTENT_TYPE" => "application/json")
    assert_response :bad_request
    post endpoint(@patient, "documents") + "?id=1", params: { id_number: nil, version: 0 }, as: :json, headers: @headers
    assert_response :bad_request
    [ { reason: "unused" }, { reason: "needed", replace_self: [ 1, nil, 0 ] },
      { reason: "needed", same_name: [] } ].each do |bad|
      submit(@archive, "restore", bad.merge(version: 0))
      assert_response :bad_request
    end
    assert_equal 0, @patient.reload.lock_version
    assert_predicate @archive.reload, :deleted_at?
  end

  test "foreign, inactive and missing rows stay hidden, and a token never crosses apps" do
    [ @foreign, @archive, "01", "0", 2**63 ].each do |row|
      get endpoint(row, "documents"), headers: @headers
      assert_response :not_found
      submit(row, "documents", { version: 0, id_number: nil })
      assert_response :not_found
      submit(row, "archive", { version: 0, reason: "unused" })
      assert_response :not_found
    end
    submit(@archive, "restore", { version: 0, reason: "mistake" }, headers: auth(@other))
    assert_response :not_found
    get base(@apps.last) + "/archived", headers: @headers
    assert_response :unauthorized
    submit(@patient, "documents", { version: 0, id_number: nil }, app: @apps.last)
    assert_response :unauthorized
    @buyer.update!(status: "disabled")
    submit(@patient, "documents", { version: 0, id_number: nil })
    assert_response :forbidden
    assert_predicate @archive.reload, :deleted_at?
    assert_equal 0, @patient.reload.lock_version
  end

  private

  def auth(user = @buyer, app = @apps.first)
    binding = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding).fetch(:token)}" }
  end

  def base(app = @apps.first) = api_mini_program_patients_path(app.appid)

  def endpoint(row, action, app = @apps.first)
    "#{base(app)}/#{row.is_a?(Patient) ? row.id : row}/#{action}"
  end

  def submit(row, action, body, app: @apps.first, headers: @headers)
    post endpoint(row, action, app), params: body, headers: headers, as: :json
  end
end
