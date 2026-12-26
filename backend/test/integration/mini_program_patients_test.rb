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

  test "no alternate owner, archive, filter or write endpoint" do
    [ { user_id: @other.id }, { archived: 1 }, { id: 1 }, { page: 1 } ].each do |query|
      get @path, headers: auth(@token), params: query
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
    end
    assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path(@path, method: :post) }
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

  private

  def choices(token = @token, app = @program)
    get api_mini_program_patients_path(app.appid), headers: auth(token)
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal [ "items" ], response.parsed_body.keys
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
