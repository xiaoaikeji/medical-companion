require "test_helper"

class PatientsFlowTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @owner, @foreign = %w[青禾 星月].map { |n| User.create!(platform: "wechat", nickname: n) }
    @admin = create_authorized_admin!(username: "patient_super")
    @operator = create_authorized_admin!(username: "patient_operator", role: "operator")
    @desk = create_authorized_admin!(username: "patient_desk", role: "customer_service")
    @row = Patient.create!(user: @owner, name: "陈小敏", phone: "13900007654", relationship: "本人",
      id_number: "TEST-ID-1234", profile: { mobility: "私密照护", emergency_contact: { name: "小白", phone: "123456" } })
    @other = Patient.create!(user: @foreign, name: "陈小敏", id_number: "TEST-ID-1234")
    @deleted = Patient.create!(user: @owner, name: "已删除", deleted_at: Time.current)
    @service = Service.create!(name: "代取报告", price: 8900, duration: 60, category: Category.create!(kind: "service", name: "便民代办"),
      enabled: true, location_type: "hospital", rules: { no_skill_required: true, requires_presence: false, required_documents: [ 1, 2 ] })
    @log = Patients::Audit.write!("create", @owner, @row, fields: %w[name id_number])
  end

  test "an old family page does not hide matching records or expose other owners" do
    sign_in @desk
    get admins_user_patients_path(@owner, document: "insurance", page: 96, back: { status: "active" })
    assert_response :ok
    assert_select "tbody tr", count: 1
    target = admins_user_patient_path(@owner, @row, document: "insurance", back: { status: "active" })
    assert_select "tbody a[href=?]", target, count: 2
    assert_select ".empty", count: 0
    get admins_user_patients_path(@owner, document: "id", page: 96)
    assert_select ".empty", count: 1
  end

  test "every role can only see a scoped checklist, preserves filters, and has no write route" do
    [ @desk, @operator, @admin ].each do |actor|
      sign_in actor
      get admins_user_path(@owner, page: 2, status: "active")
      assert_response :ok
      assert_select "a[href*='/patients']", text: /家庭档案/
      back = { page: 2, status: "active" }
      get admins_user_patients_path(@owner, document: "insurance", back: back)
      assert_response :ok
      assert_select "h1", text: "家庭档案"
      assert_select "thead th", text: "姓名"
      assert_select "tbody tr", count: 1
      assert_select "#sidebar-menu .dropdown-item[aria-current=page]", text: "用户列表"
      assert_select "a[href=?]", admins_user_path(@owner, back), text: /返回用户详情/
      assert_masked
      get admins_user_patient_path(@owner, @row, service_id: @service.id, document: "insurance", back: back)
      assert_response :ok
      assert_select "a[href=?]", admins_user_patients_path(@owner, document: "insurance", back: back), text: /返回家庭档案/
      assert_select "h1", text: "家庭档案详情"
      assert_select "option[selected]", text: "代取报告"
      assert_match(/符合项目预设/, response.body)
      assert_match(/提醒建档人补充/, response.body)
      assert_masked
      get admins_user_patient_path(@owner, @other)
      assert_response :not_found
      get admins_user_patient_path(@owner, @deleted)
      assert_response :not_found
    end
    [ :patch, :put, :delete, :post ].each do |method|
      path = method == :post ? admins_user_patients_path(@owner) : admins_user_patient_path(@owner, @row)
      assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path(path, method: method) }
    end
  end

  test "scoped account grants and service grants are rechecked on direct requests" do
    sign_in @desk
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @owner.id ]))
    get admins_user_patient_path(@owner, @row)
    assert_response :ok
    assert_select "#service", count: 0
    get admins_user_patient_path(@owner, @row, service_id: @service.id)
    assert_response :forbidden
    get admins_user_patients_path(@foreign)
    assert_response :not_found
    get admins_user_patient_path(@foreign, @other)
    assert_response :not_found
    grant.delete
    get admins_user_patient_path(@owner, @row)
    assert_response :not_found
    get admins_user_patients_path(@owner)
    assert_response :not_found
  end

  test "only a global administrator sees a redacted audit, with a validated return link" do
    [ @operator, @desk ].each do |actor|
      sign_in actor
      get admins_operation_log_path(@log)
      assert_response :not_found
      sign_in actor
      get admins_user_patient_path(@owner, @row, from_log: @log.id)
      assert_response :not_found
    end
    sign_in @admin
    get admins_operation_logs_path(operation: "patient.create")
    assert_response :ok
    assert_match(/新增家庭档案/, response.body)
    get admins_operation_log_path(@log, operation: "patient.create")
    assert_response :ok
    assert_match(/家庭档案 #/, response.body)
    assert_match(/姓名、身份证/, response.body)
    assert_select "a[href*='/patients/']", count: 1
    refute_match(/TEST-ID|陈小敏|私密照护|13900007654/, response.body)
    get admins_user_patient_path(@owner, @row, from_log: @log.id, back: { operation: "patient.create" })
    assert_response :ok
    assert_select "a[href=?]", admins_operation_log_path(@log, operation: "patient.create"), text: /返回日志详情/
    get admins_user_patient_path(@foreign, @other, from_log: @log.id)
    assert_response :not_found
  end

  test "service preset accepts only known unique types" do
    sign_in @operator
    get admins_service_path(@service)
    assert_response :ok
    assert_match(/身份证、医保卡/, response.body)
    [ [ 1, 1 ], [ 0 ], [ "2" ], [ 3 ], "1" ].each do |bad|
      @service.rules["required_documents"] = bad
      assert_not @service.valid?
    end
  end

  private

  def assert_masked
    assert_match(/陈＊＊/, response.body)
    refute_match(/TEST-ID|陈小敏|私密照护|13900007654|小白|已删除/, response.body)
    assert_select "a[href*='/patients/'][href*='/edit'], form[action*='/patients']", count: 0
  end
end
