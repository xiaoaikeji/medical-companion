require "test_helper"

class TakerDecisionsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @operator = create_authorized_admin!(username: "caremanager", role: "operator")
    @owner = create_authorized_admin!(username: "careowner", role: "super_admin")
    @support = create_authorized_admin!(username: "caredesk", role: "customer_service")
    @user = User.create!(platform: "wechat", nickname: "清泉")
    @area = Area.create!(name: "厦门", fullname: "厦门市", src: "fj", src_id: 1)
    @row = Taker.create!(area: @area, user: @user, name: "张琴", nickname: "阿琴陪诊", phone: "13800000011",
      profile: { preferences: { excluded_service_ids: [ 17 ] }, schedule: { dates: {} } },
      audit: { blocked_service_ids: [ 23 ], approved_service_ids: [ 9_000_000_042 ] }, note: "内部约访计划")
    @skill = Skill.create!(name: "门诊陪同", kind: 1, enabled: true)
    @item = @row.taker_skills.create!(skill: @skill, status: 1)
    sign_in @operator
  end

  test "pending tasks expand from the header only when more than three are available" do
    %w[老年陪护 门诊分诊引导].each do |name|
      @row.taker_skills.create!(skill: Skill.create!(name: name, kind: 1, enabled: true), status: 0)
    end
    get admins_taker_path(@row)
    assert_response :ok
    assert_select "#personnel-tasks [data-pending-task]", count: 3
    assert_select "#personnel-tasks [data-bs-toggle=collapse], #more-personnel-tasks", count: 0

    other = Skill.create!(name: "普通话沟通", kind: 1, enabled: true)
    @row.taker_skills.create!(skill: other, status: 0)
    get admins_taker_path(@row)
    assert_response :ok
    assert_select "#personnel-tasks .card-header button[aria-controls=more-personnel-tasks][aria-expanded=false]"
    assert_select "#personnel-tasks .card-header .badge", text: "4"
    assert_select "#personnel-tasks details, #personnel-tasks summary", count: 0
    assert_select "#personnel-tasks > .list-group > [data-pending-task]", count: 3
    assert_select "#more-personnel-tasks.collapse [data-pending-task]", count: 1
    assert_select "#personnel-tasks a[href=?]", qualification_admins_taker_path(@row, skill_id: other.id), text: "审核"
  end

  test "admission is independent of the binding and of other pending or expired certificates" do
    @row.update!(user: nil)
    @row.taker_skills.create!(skill: Skill.create!(name: "急救员证", kind: 2, enabled: true), status: 0)
    Setting.create!(key: "booking", settings: { "taker_apply" => false })
    context = { status: "0", binding: "unbound", page: "2" }
    data = form_for("admit", context)
    assert_select ".page-header .flex-nowrap > a.btn:not(.btn-sm)", count: 3
    assert_select ".page-header a[aria-label='返回列表'] span.d-none.d-sm-inline", text: "列表"
    assert_select "#admission .card-footer button.btn.px-2.px-xxl-3", count: 2
    submit(data.merge(verified: "0"), context)
    assert_response :unprocessable_content
    assert_select "#personnel-admit[data-reopen]"
    assert_equal 0, @row.reload.status
    assert_difference("Log.where(action: 'taker.admit').count") { submit(data, context) }
    assert_redirected_to admins_taker_path(@row, context)
    follow_redirect!
    assert_select "a[href=?]", admins_takers_path(context), text: "返回列表"
    assert_includes response.body, "待绑定"
    assert_nil @row.reload.user_id
    assert_nil @row.applied_at
    assert_equal 4, @row.status
    assert_equal @operator.id, @row.audit["reviewer_id"]
    assert @row.audit["reviewed_at"].present?
    assert_not @row.audit.key?("agreed_at")
    assert_equal [ 1, 0 ], @row.taker_skills.order(:id).pluck(:status)
    assert_no_difference("Log.count") { submit(data) }
    assert_response :see_other
    assert_equal 4, @row.reload.status
    binding = TakerBinding.new(@operator, @row)
    binding.bind!(account_id: @user.id, token: binding.confirmation(@user), verified: "1")
    assert_equal [ @user.id, 4 ], @row.reload.values_at(:user_id, :status)
  end

  test "zero effective skills, invalid requests and a stopped catalog cannot bypass a review" do
    data = form_for("admit")
    @skill.update!(enabled: false)
    assert_no_difference("Log.count") { submit(data) }
    get admins_taker_path(@row)
    assert_select "#personnel-admit", count: 0
    assert_select "#personnel-decline"
    assert_includes response.body, "至少一项"
    assert_no_difference("Log.count") do
      %w[admit restore suspend reapply other].each do |decision|
        review = TakerReview.new(@row, Admins::UserAccess.new(@operator))
        token = TakerDecision.new(@operator, @row).token(decision, review)
        submit({ decision: decision, token: token, verified: "1", reason: "核对档案" })
      end
    end
    assert_equal 0, @row.reload.status
  end

  test "return for correction, edit, explicit resubmission and admission preserve original evidence" do
    @row.update!(applied_at: 3.days.ago, audit: @row.audit.merge("agreement_version" => "v3", "agreed_at" => 4.days.ago.iso8601))
    original = @row.reload.attributes.slice("user_id", "applied_at", "profile")
    agreement = @row.audit
    data = form_for("decline")
    assert_no_difference("Log.count") do
      [ "　 ", "https://example.org/id.jpg", @row.phone ].each do |reason|
        submit(data.merge(reason: reason))
        assert_response :unprocessable_content
        assert_select "#personnel-decline[data-reopen]"
      end
    end
    submit(data.merge(reason: "请更正服务范围"))
    assert_equal 2, @row.reload.status
    assert_equal "请更正服务范围", @row.audit["reason"]
    old = form_for("reapply")
    assert_includes response.body, "请更正服务范围"
    get edit_admins_taker_path(@row)
    assert_select "[data-change-impact]"
    patch admins_taker_path(@row), params: { taker: { token: css_select("#taker_token").first["value"], nickname: "阿琴",
      name: @row.name, phone: @row.phone, area_id: @area.id, range_parent: @area.id, area_ids: [ "" ], status: 1 } }
    assert_equal "阿琴", @row.reload.nickname
    assert_equal 2, @row.status
    assert_no_difference("Log.count") { submit(old) }
    assert_no_difference("Taker.count") { submit(form_for("reapply")) }
    assert_equal 0, @row.reload.status
    sign_in @owner
    submit(form_for("admit"))
    assert_equal 4, @row.reload.status
    assert_equal original, @row.attributes.slice(*original.keys)
    assert_equal agreement, @row.audit.slice(*agreement.keys)
    assert_not @row.audit.key?("reason")
    assert_equal @owner.id, @row.audit["reviewer_id"]
    assert_equal @item.id, @row.taker_skills.sole.id
    log = Log.where(action: "taker.decline").sole
    assert_equal [ 0, 2, "请更正服务范围" ], log.details.values_at("before_status", "after_status", "reason")
    get admins_operation_log_path(log, operation: log.action, page: 2)
    assert_response :ok
    assert_includes response.body, "请更正服务范围"
    assert_select "a[href=?]", admins_taker_path(@row, from_log: log.id, back: { operation: log.action, page: "2" })
    refute_includes response.body, @row.phone
  end

  test "suspension and recovery restore only the prior personnel status without changing other records" do
    submit(form_for("admit"))
    audit = @row.reload.audit
    [ 4, 1 ].each do |previous|
      @row.update!(status: previous)
      prior = @row.reload.attributes.except("updated_at", "status", "audit")
      stop = form_for("suspend")
      assert_no_difference("Log.count") { submit(stop.merge(reason: "  ")) }
      submit(stop)
      assert_equal 3, @row.reload.status
      assert_equal previous, @row.suspended_from
      assert_equal "active", @user.reload.status
      assert_equal "审核通过", @row.review_result
      assert_no_difference("Log.count") { submit(stop) }
      restore = form_for("restore")
      @user.update!(status: "disabled")
      assert_no_difference("Log.count") { submit(restore) }
      assert_equal 3, @row.reload.status
      restore = form_for("restore")
      assert_includes response.body, "用户账号已停用"
      [ { reason: "" }, { verified: "0" }, { decision: "admit" } ].each do |invalid|
        assert_no_difference("Log.count") { submit(restore.merge(invalid)) }
      end
      submit(restore.merge(status: 4, user_id: ""))
      assert_equal previous, @row.reload.status
      assert_equal "disabled", @user.reload.status
      assert_equal audit, @row.audit
      expected = prior.merge("staff_epoch" => prior.fetch("staff_epoch") + 1)
      assert_equal expected, @row.attributes.except("updated_at", "status", "audit")
      assert_equal 1, @item.reload.status
      assert_no_difference("Log.count") { submit(restore) }
      @user.update!(status: "active")
    end
  end

  test "suspension and recovery roll back on audit failure and accept an ordinary calendar date" do
    submit(form_for("admit"))
    %w[suspend restore].each do |action|
      before = @row.reload.attributes
      data = form_for(action).merge(reason: "核对 2026-12-23 的进修安排")
      fail_log = ->(log) { raise ActiveRecord::RecordNotSaved if log.action == "taker.#{action}" }
      begin
        Log.set_callback(:create, :before, fail_log)
        assert_no_difference("Log.count") { submit(data) }
        assert_includes flash[:alert], "未保存"
        assert_equal before, @row.reload.attributes
      ensure
        Log.skip_callback(:create, :before, fail_log)
      end
      assert_difference("Log.count") { submit(data) }
      assert_equal action == "suspend" ? 3 : 4, @row.reload.status
    end
  end

  test "historical ambiguity, conflicting decisions and missing evidence fail closed" do
    @row.update!(status: 3, audit: { reason: "暂停" })
    [ nil, [ 0, 3 ], [ 4, 1 ] ].each do |old|
      if old
        Log.record!(actor: @operator, target: @row, action: "taker.suspend", category: "personnel",
          details: { before_status: old.first, after_status: old.last })
      end
      get admins_taker_path(@row)
      assert_select "#personnel-restore", count: 0
      assert_includes response.body, "当前不能恢复"
      assert_equal "暂无可用审核结果", @row.review_result
      operation = TakerDecision.new(@operator, @row)
      token = operation.token("restore", TakerReview.new(@row, Admins::UserAccess.new(@operator)))
      assert_raises(TakerChange::Conflict) { operation.apply!(decision: "restore", verified: "1", reason: "复核", token: token) }
    end
  end

  test "a stale decision cannot cross changes to area, skills, renewal, proofs, expiry or service requirements" do
    stale = form_for("admit")
    @area.update!(fullname: "厦门")
    assert_no_difference("Log.count") { submit(stale) }
    stale = form_for("admit")
    @item.update!(details: { renewal: { status: "pending" }, attachment_ids: [ 11 ] }, expires_at: 1.hour.from_now)
    assert_no_difference("Log.count") { submit(stale) }
    stale = form_for("admit")
    @item.update!(details: @item.details.merge("attachment_ids" => [ 13 ]))
    assert_no_difference("Log.count") { submit(stale) }
    stale = form_for("admit")
    travel 2.hours do
      assert_no_difference("Log.count") { submit(stale) }
      assert_equal 0, @row.reload.status
    end
    submit(form_for("admit"))
    submit(form_for("suspend"))
    service = Service.create!(name: "检查陪同", price: 1000, duration: 60, category: Category.create!(name: "陪诊", kind: "service"),
      rules: { "requires_presence" => true, "no_skill_required" => true }, enabled: true)
    stale = form_for("restore")
    service.update!(rules: service.rules.merge("manual_approval_required" => true))
    assert_no_difference("Log.count") { submit(stale) }
    stale = form_for("restore")
    assert_select "[data-match=limited] .badge", text: "待授权"
    assert_select "[data-match=limited]", text: /需平台单独确认/
    travel 2.hours do
      assert_no_difference("Log.count") { submit(stale) }
      assert_equal 3, @row.reload.status
      restore = form_for("restore")
      assert_includes response.body, "已到期"
      assert_includes response.body, "续证待审核"
      submit(restore)
      assert_equal 4, @row.reload.status
      assert_equal "已到期", @item.reload.result
      refute_includes @row.audit["approved_service_ids"], service.id
    end
  end

  test "suspended personnel are independent from the user account and history follows existing log scope" do
    submit(form_for("admit"))
    submit(form_for("suspend"))
    log = Log.where(action: "taker.suspend").sole
    @user.update!(status: "disabled")
    @user.update!(status: "active")
    assert_equal 3, @row.reload.status
    get admins_user_path(@user)
    assert_includes response.body, "已停用"
    sign_in @support
    get admins_user_path(@user)
    assert_includes response.body, "入驻审核 · 审核通过"
    [ "内部约访计划", "临时离岗", @row.phone, @row.name, "停用原因", "/admins/takers" ].each { |hidden| refute_includes response.body, hidden }
    get admins_operation_log_path(log)
    assert_response :not_found
    get admins_taker_path(@row)
    assert_response :forbidden
    sign_in @owner
    get admins_operation_log_path(log)
    assert_response :ok
    assert_includes response.body, "临时离岗"
  end

  test "support, a different administrator, revocation, deleted personnel and log errors cannot mutate the record" do
    data = form_for("admit")
    sign_in @support
    submit(data)
    assert_response :forbidden
    sign_in @owner
    assert_no_difference("Log.count") { submit(data) }
    sign_in @operator
    fail_log = ->(log) { raise ActiveRecord::RecordNotSaved if log.action == "taker.admit" }
    begin
      Log.set_callback(:create, :before, fail_log)
      assert_no_difference("Log.count") { submit(data) }
      assert_includes flash[:alert], "未保存"
      assert_equal 0, @row.reload.status
      assert_nil @row.audit["reviewed_at"]
    ensure
      Log.skip_callback(:create, :before, fail_log)
    end
    grant = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => []))
    submit(data)
    assert_response :forbidden
    assert_equal 0, @row.reload.status
    sign_in @owner
    data = form_for("admit")
    @row.update!(deleted_at: Time.current)
    submit(data)
    assert_response :not_found
    assert_equal 0, @row.reload.status
  end

  private

  def form_for(action, context = {})
    get admins_taker_path(@row, context)
    assert_response :ok
    token = css_select("#personnel-#{action} input[name='personnel_review[token]']").first
    assert token, "missing #{action}"
    { token: token["value"], decision: action, reason: "临时离岗", verified: "1" }
  end

  def submit(data, context = {})
    post decide_admins_taker_path(@row, context), params: { personnel_review: data }
  end
end
