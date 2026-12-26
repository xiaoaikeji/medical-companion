require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPatientsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @other_app = %w[patientsA patientsB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @user, @other = %w[甲 乙].map { |name| User.create!(platform: "wechat", nickname: name) }
    @token = issue(@user)
    @path = api_mini_program_patients_path(@program.appid)
  end

  test "the authenticated account sees only its active choices, without other profile data or document reads" do
    assert_empty choices
    row = Patient.create!(user: @user, name: "同名", relationship: "本人", phone: "13900007654",
      id_number: "TEST-ID-1234", insurance_number: "TEST-CARD-9876", profile: { mobility: "私密照护" })
    other = Patient.create!(user: @other, name: row.name, relationship: "本人", phone: row.phone)
    Patient.create!(user: @user, name: row.name, relationship: "本人", deleted_at: Time.current)
    row.update!(birthday: "1991-01-01")
    assert_queries_match(/FROM "patients"/i, count: 1) do
      assert_no_queries_match(/SELECT "patients"\.\*|id_number|insurance_number|FROM "appointments"/i) do
        assert_equal [ { "id" => row.id, "version" => row.lock_version, "name" => row.name, "relationship" => "本人",
          "year" => nil, "phone_tail" => nil } ], choices
      end
    end
    assert_equal [ row.id ], choices(issue(@user, @other_app), @other_app).pluck("id")
    assert_equal [ other.id ], choices(issue(@other)).pluck("id")
    row.update!(deleted_at: Time.current)
    assert_empty choices
  end

  test "namesakes use relationship then year then only the last four digits, with no default choice" do
    %w[13900000001 13900000002].each do |phone|
      Patient.create!(user: @user, name: "小雨", phone: phone, birthday: "2001-09-10")
    end
    Patient.create!(user: @user, name: "小雨", birthday: "2002-11-12", phone: "13900000003")
    Patient.create!(user: @user, name: "小雨", relationship: "妹妹", birthday: "2002-11-12", phone: "13900000004")
    Patient.create!(user: @user, name: "星月")
    Patient.create!(user: @user, name: "星月", phone: "1234")
    data = choices
    assert_equal 6, data.pluck("id").uniq.size
    assert_equal [ nil, nil, nil, "妹妹", nil, nil ], data.pluck("relationship")
    assert_equal [ 2001, 2001, 2002, nil, nil, nil ], data.pluck("year")
    assert_equal [ "0001", "0002", nil, nil, nil, nil ], data.pluck("phone_tail")
    refute_match(/1390000|09-10|11-12|本人|default|selected/, response.body)
  end

  test "no alternate owner, archive, filter, replacement or delete endpoint" do
    [ { user_id: @other.id }, { archived: 1 }, { id: 1 }, { page: 1 } ].each do |query|
      get @path, headers: auth(@token), params: query
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
    end
    %i[put delete].each do |method|
      assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path("#{@path}/1", method: method) }
    end
  end

  test "missing, expired, wrong app, disabled account and paused application never return records" do
    Patient.create!(user: @user, name: "不应返回")
    get @path
    assert_response :unauthorized
    get api_mini_program_patients_path(@other_app.appid), headers: auth(@token)
    assert_response :unauthorized
    travel 31.days do
      get @path, headers: auth(@token)
      assert_response :unauthorized
      assert_equal "session_expired", response.parsed_body["code"]
    end
    MiniProgramSession.new(@program, @token).revoke!
    get @path, headers: auth(@token)
    assert_response :unauthorized
    @token = MiniProgramSession.issue!(UserApp.for_app(@program).find_by!(user: @user)).fetch(:token)
    @user.update!(status: "disabled")
    get @path, headers: auth(@token)
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]
    @program.update!(status: "disabled")
    get @path, headers: auth(@token)
    assert_response :forbidden
    assert_equal "disabled", response.parsed_body["status"]
    refute response.parsed_body.key?("items")
  end

  test "name alone works, returns only the new id and version, and rechecks the actual limit" do
    assert_empty choices
    assert_equal Directory::PATIENT_LIMIT, response.parsed_body["patient_limit"]
    limit = Setting.create!(key: "booking", settings: { patient_limit: 2 })
    create_patient({ name: "  青山  " })
    assert_response :created
    row = Patient.sole
    assert_equal({ "id" => row.id, "version" => row.lock_version }, response.parsed_body)
    assert_equal @user.id, row.user_id
    assert_equal "青山", row.name
    assert_nil row.relationship
    assert_nil row.phone
    assert_equal [ row.id ], choices.pluck("id")
    assert_equal 2, response.parsed_body["patient_limit"]
    limit.update!(settings: { patient_limit: 1 })
    assert_no_difference("Patient.count") do
      create_patient({ name: "绿水" })
      assert_response :unprocessable_content
      assert_match(/上限/, response.parsed_body["message"])
    end
    assert_equal [ row.id ], choices.pluck("id")
    assert_equal 1, response.parsed_body["patient_limit"]
  end

  test "namesakes and the previous self need independent current confirmations without document hints" do
    old = Patient.create!(user: @user, name: "重名", relationship: "本人", id_number: "TEST-ID-4321")
    other = Patient.create!(user: @other, name: old.name, relationship: "本人")
    form = { name: old.name, relationship: "本人" }
    assert_no_difference("Patient.count") do
      create_patient(form)
      assert_response :conflict
      assert_equal %w[code message], response.parsed_body.keys.sort
      assert_equal "patient_confirmation_required", response.parsed_body["code"]
      create_patient(form, same_name: [ old.id ])
      assert_response :conflict
      assert_match(/本人/, response.parsed_body["message"])
      create_patient(form, same_name: [ old.id ], replace_self: [ other.id, other.lock_version ])
      assert_response :conflict
      previous = [ old.id, old.lock_version ]
      old.update!(birthday: "1989-01-01")
      create_patient(form, same_name: [ old.id ], replace_self: previous)
      assert_response :conflict
      assert_equal "本人", old.reload.relationship
    end
    confirmed = { same_name: [ old.id ], replace_self: [ old.id, old.lock_version ] }
    assert_difference("Patient.count", 1) { create_patient(form, **confirmed) }
    assert_response :created
    created = response.parsed_body.fetch("id")
    assert_nil old.reload.relationship
    assert_equal "TEST-ID-4321", old.id_number
    assert_equal "本人", other.reload.relationship
    assert_equal [ created ], Patient.active.where(user: @user, relationship: "本人").pluck(:id)
    assert_no_difference("Patient.count") do
      create_patient(form, **confirmed)
      assert_response :conflict
    end
    assert_equal [ old.id, created ], choices.pluck("id")
  end

  test "only the owner can save optional care details, with no write from other apps or foreign fields" do
    form = { name: "青山", relationship: "家人", phone: "13900007654", profile: { care_needs: [ "慢行" ],
      languages: [ "粤语" ], mobility: "轮椅", emergency_contact: { name: "联系人", phone: "13900000002" } } }
    assert_no_difference("Patient.count") do
      post @path, params: { patient_form: form }, as: :json
      assert_response :unauthorized
      post api_mini_program_patients_path(@other_app.appid), params: { patient_form: form }, headers: auth(@token), as: :json
      assert_response :unauthorized
      [ { user_id: @other.id }, { id: 1 }, { id_number: "private" }, { insurance_number: "private" } ].each do |extra|
        create_patient(form.merge(extra))
        assert_response :bad_request
      end
      create_patient(form, user_id: @other.id)
      assert_response :bad_request
      create_patient(form, same_name: true)
      assert_response :bad_request
      create_patient(form, replace_self: [ 1, 0 ])
      assert_response :bad_request
      create_patient(form.merge(profile: { emergency_contact: { name: "联系人" } }))
      assert_response :unprocessable_content
    end
    create_patient(form)
    assert_response :created
    row = Patient.sole
    assert_equal @user.id, row.user_id
    assert_equal "轮椅", row.profile.fetch("mobility")
    assert_equal [ "粤语" ], row.profile.fetch("languages")
    audit = Log.where(target_type: "Patient", target_id: row.id).sole
    refute_match(/1390000|青山|轮椅|粤语|慢行/, [ audit.details, response.body ].to_s)
  end

  test "single record is own and active, with only editable data, never full phones or document hints" do
    row = Patient.create!(user: @user, name: "木兰", birthday: "1990-01-02", phone: "13900000001",
      relationship: "本人", gender: 1, id_number: "TEST-DOC-5432", insurance_number: "TEST-CARD-2211",
      profile: { languages: %w[粤语 国语], mobility: "慢行", care_needs: %w[搀扶 提醒],
        emergency_contact: { name: "家人", phone: "13900000002" } })
    assert_no_queries_match(/SELECT "patients"\.\*|id_number|insurance_number|FROM "appointments"/i) do
      get "#{@path}/#{row.id}", headers: auth(@token)
    end
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal({ "id" => row.id, "version" => 0, "name" => "木兰", "birthday" => "1990-01-02",
      "relationship" => "本人", "has_phone" => true, "phone_tail" => "0001",
      "profile" => { "languages" => %w[粤语 国语], "care_needs" => %w[搀扶 提醒], "mobility" => "慢行",
        "emergency_contact" => { "name" => "家人", "phone_tail" => "0002" } } }, response.parsed_body)
    get "#{api_mini_program_patients_path(@other_app.appid)}/#{row.id}", headers: auth(issue(@user, @other_app))
    assert_response :ok
    assert_equal row.id, response.parsed_body["id"]
    row.update!(phone: "4321", profile: { emergency_contact: { name: "甲", phone: "01" } })
    get "#{@path}/#{row.id}", headers: auth(@token)
    assert_nil response.parsed_body["phone_tail"]
    assert_nil response.parsed_body.dig("profile", "emergency_contact", "phone_tail")
  end

  test "foreign, deleted and missing records look alike on both paths, and an old app or session cannot act" do
    foreign = Patient.create!(user: @other, name: "不可见")
    archived = Patient.create!(user: @user, name: "不可见", deleted_at: Time.current)
    own = Patient.create!(user: @user, name: "本人资料")
    body = { patient_form: { name: "不应保存" }, version: 0 }
    [ foreign.id, archived.id, "0", "01", 2**63, "p1" ].each do |id|
      path = "#{@path}/#{id}"
      get path, headers: auth(@token)
      assert_response :not_found
      assert_equal "patient_unavailable", response.parsed_body["code"]
      hidden = response.body
      patch path, params: body, headers: auth(@token), as: :json
      assert_response :not_found
      assert_equal hidden, response.body
    end
    path = "#{@path}/#{own.id}"
    [ [ path, {} ], [ "#{api_mini_program_patients_path(@other_app.appid)}/#{own.id}", auth(@token) ] ].each do |target, headers|
      get target, headers: headers
      assert_response :unauthorized
      patch target, params: body, headers: headers, as: :json
      assert_response :unauthorized
    end
    travel 31.days do
      get path, headers: auth(@token)
      assert_response :unauthorized
      patch path, params: body, headers: auth(@token), as: :json
      assert_response :unauthorized
    end
    binding = UserApp.for_app(@program).find_by!(user: @user)
    [ binding, @user, @program ].each do |record|
      record.update!(status: "disabled")
      get path, headers: auth(@token)
      assert_response :forbidden
      patch path, params: body, headers: auth(@token), as: :json
      assert_response :forbidden
      if record == binding
        binding.update!(status: "active")
        get path, headers: auth(@token)
        assert_response :unauthorized
        @token = MiniProgramSession.issue!(binding).fetch(:token)
      end
    end
    assert_equal "本人资料", own.reload.name
    assert_equal "不可见", foreign.reload.name
    assert_equal "不可见", archived.reload.name
  end

  test "PATCH needs a current version and exact allowlist, and never clears a missing field" do
    row = Patient.create!(user: @user, name: "原名", phone: "13900004321", relationship: "家人", birthday: "1996-02-02",
      profile: { languages: %w[甲 乙], care_needs: %w[慢行 看护], emergency_contact: { name: "甲", phone: "13900001234" } },
      id_number: "TEST-DOC-5432")
    path = "#{@path}/#{row.id}"
    body = { version: 0, patient_form: { name: "新名" } }
    get path, params: { user_id: @other.id }, headers: auth(@token)
    assert_response :bad_request
    patch "#{path}?archived=1", params: body, headers: auth(@token), as: :json
    assert_response :bad_request
    [ body.except(:version), body.merge(version: "0"), body.merge(version: -1), body.merge(same_name: [ row.id ]),
      body.merge(replace_self: [ row.id, 0 ]), body.merge(patient_form: {}), body.merge(patient_form: { user_id: @other.id }),
      body.merge(patient_form: { gender: 2 }), body.merge(patient_form: { id_number: nil }),
      body.merge(patient_form: { insurance_number: "new" }) ].each do |bad|
      patch path, params: bad, headers: auth(@token), as: :json
      assert_response :bad_request
    end
    [ { name: " " }, { profile: nil }, { profile: { invalid_key: nil } },
      { profile: { emergency_contact: { phone: nil } } }, { phone: "TEST-DOC-5432" } ].each do |form|
      patch path, params: body.merge(patient_form: form), headers: auth(@token), as: :json
      assert_response :unprocessable_content
    end
    assert_equal 0, row.reload.lock_version
    form = { name: "新名", profile: { emergency_contact: { name: "乙" }, mobility: "轮椅" } }
    post path, params: body.merge(patient_form: form),
      headers: auth(@token).merge("X-HTTP-Method-Override" => "PATCH"), as: :json
    assert_response :ok
    assert_equal({ "id" => row.id, "version" => 1 }, response.parsed_body)
    assert_equal "新名", row.reload.name
    assert_equal "13900004321", row.phone
    assert_equal({ "name" => "乙", "phone" => "13900001234" }, row.profile["emergency_contact"])
    assert_equal %w[甲 乙], row.profile["languages"]
    assert_equal %w[慢行 看护], row.profile["care_needs"]
    assert_equal "TEST-DOC-5432", row.id_number
    log = Log.find_by!(target_type: "Patient", target_id: row.id, action: "patient.edit")
    refute_match(/新名|1390000|轮椅|5432/, log.details.to_s)
    patch path, params: body, headers: auth(@token), as: :json
    assert_response :conflict
    assert_equal "patient_changed", response.parsed_body["code"]
    patch path, headers: auth(@token), as: :json, params: { version: 1, patient_form: { birthday: nil, phone: nil,
      relationship: nil, profile: { emergency_contact: nil, languages: nil, mobility: nil } } }
    assert_response :ok
    assert_nil row.reload.birthday
    assert_nil row.phone
    assert_nil row.relationship
    assert_equal({ "care_needs" => %w[慢行 看护] }, row.profile)
  end

  test "editing at capacity keeps namesakes separate and reconfirms a changed previous self" do
    previous = Patient.create!(user: @user, name: "同名", relationship: "本人", id_number: "TEST-DOC-1234")
    target = Patient.create!(user: @user, name: "旧名")
    Setting.create!(key: "booking", settings: { patient_limit: 1 })
    path = "#{@path}/#{target.id}"
    body = { version: 0, patient_form: { name: previous.name, relationship: "本人" } }
    patch path, headers: auth(@token), params: body, as: :json
    assert_response :conflict
    assert_equal "patient_confirmation_required", response.parsed_body["code"]
    assert_equal %w[code message], response.parsed_body.keys.sort
    previous.update!(birthday: "1980-01-01")
    patch path, headers: auth(@token), params: body.merge(replace_self: [ previous.id, 0 ]), as: :json
    assert_response :conflict
    assert_equal "旧名", target.reload.name
    assert_equal "本人", previous.reload.relationship
    patch path, headers: auth(@token), params: body.merge(replace_self: [ previous.id, previous.lock_version ]), as: :json
    assert_response :ok
    assert_equal({ "id" => target.id, "version" => 1 }, response.parsed_body)
    assert_equal "本人", target.reload.relationship
    assert_nil previous.reload.relationship
    assert_equal "TEST-DOC-1234", previous.id_number
    assert_nil target.id_number
    assert_equal [ previous.id, target.id ], Patient.active.where(user: @user, name: "同名").order(:id).ids
  end

  private

  def create_patient(form, **confirmation)
    post @path, params: { patient_form: form, **confirmation }, headers: auth(@token), as: :json
  end

  def choices(token = @token, app = @program)
    get api_mini_program_patients_path(app.appid), headers: auth(token)
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal %w[items patient_limit], response.parsed_body.keys.sort
    response.parsed_body.fetch("items")
  end

  def issue(user, app = @program)
    identity = UserApp.create!(app: app, user: user, openid: "test-#{user.id}")
    MiniProgramSession.issue!(identity).fetch(:token)
  end

  def auth(token)
    { "Authorization" => "Bearer #{token}" }
  end
end
