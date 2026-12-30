require "test_helper"

class OperationLogsTest < ActionDispatch::IntegrationTest
  test "operators and customer service see their own actions and only root sees both" do
    operator, support, root = %w[operator customer_service super_admin].map do |role|
      create_authorized_admin!(username: role, role: role)
    end
    personal_logs = [ operator, support ].index_with do |admin|
      login(admin)
      patch admins_personal_appearance_path, params: { revision: AppearanceSettings.new(admin: admin).revision,
        appearance: { theme_primary: "purple" } }, as: :json
      assert_response :success
      Log.find_by!(action: "personal_appearance.update", actor_id: admin.id)
    end
    login(root)
    patch admins_administrator_path(operator), params: { administrator: { revision: operator.reload.managed_revision, name: "运营" } }
    assert_redirected_to admins_administrators_path
    targeted = Log.find_by!(action: "admin.update", actor_id: root.id, target_id: operator.id)

    callback = Log.record!(source: "webhook", category: "payment", action: "payment.notify", actor: operator)
    unlisted = Log.record!(category: "security", action: "internal.check", actor: support)
    background = Log.record!(source: "job", category: "security", action: "storage_settings.refresh", actor: operator)
    other_category = Log.record!(category: "payment", action: "admin.update", actor: support)
    failed_login = Log.record!(category: "security", action: "admin.sign_in", status: "failed")
    other_actor_type = Log.create!(source: "admin", category: "security", action: "admin.sign_in", status: "success",
      actor_type: "User", actor_id: operator.id)

    [ operator, support, root ].each do |admin|
      login(admin)
      hidden = [ callback, unlisted, background, other_category ]
      if admin.super_admin?
        visible = personal_logs.values + [ targeted, failed_login, other_actor_type ]
      else
        visible = [ personal_logs.fetch(admin) ]
        hidden += personal_logs.except(admin).values + [ targeted, failed_login, other_actor_type ]
      end

      assert_no_difference "Log.count" do
        get admins_operation_logs_path
        assert_response :success
        assert_select "#sidebar-menu a[href=?]", admins_operation_logs_path
        assert_select "select[name=actor_id]", count: admin.super_admin? ? 1 : 0
        visible.each { |log| assert_select "tbody td", text: "##{log.id}" }
        hidden.each { |log| assert_select "tbody td", text: "##{log.id}", count: 0 }

        get admins_operation_logs_path, params: { operation: "personal_appearance.update",
          status: "success", actor_id: admin == operator ? support.id : operator.id }
        expected = admin.super_admin? ? operator : admin
        assert_select "tbody tr", count: 1
        assert_select "tbody td", text: "##{personal_logs.fetch(expected).id}"
        get admins_operation_logs_path, params: { operation: callback.action }
        assert_select "tbody tr", count: 0

        visible.each do |log|
          get admins_operation_log_path(log)
          assert_response :success
          if log.action == "personal_appearance.update"
            assert_select "button[data-bs-target='#theme-settings']", text: "查看个人外观", count: log.target_id == admin.id ? 1 : 0
            assert_select "a", text: "查看业务记录", count: 0
          end
        end
        hidden.each do |log|
          get admins_operation_log_path(log)
          assert_response :not_found
        end
      end
    end
  end

  test "each execution status has the same label in the filter, list and detail" do
    admin = Admin.create!(username: "op", role: "operator")
    login(admin)
    labels = { "started" => "已开始", "success" => "成功", "failed" => "失败", "skipped" => "已跳过" }
    records = labels.keys.index_with do |status|
      Log.record!(category: "security", action: "admin.password", actor: admin, status: status)
    end
    labels.each do |status, label|
      filters = { operation: "admin.password", status: status }
      path = admins_operation_logs_path(filters)
      get path
      assert_response :success
      assert_select "nav[aria-label=结果] a[aria-current=page][href=?]", path, text: label
      assert_select "tbody tr", count: 1
      assert_select "tbody .badge", text: label
      detail_path = admins_operation_log_path(records.fetch(status), filters)
      assert_select "tbody a[href=?]", detail_path
      get detail_path
      assert_response :success
      assert_select ".admin-detail-fields dd .badge", text: label
    end
  end

  test "historical details show only event-specific values while keeping the original audit record" do
    admin = Admin.create!(username: "history", role: "operator")
    login(admin)
    payloads = {
      "wechat.channel_qrcode_create" => [ "wechat", {
        "channel_id" => 57, "reason" => "provider error https://example.invalid/?key=history-reason-fixture",
        "fields" => %w[secret_key], "provider" => { "message" => "history-nested-fixture" }
      } ],
      "storage_settings.update" => [ "security", {
        "fields" => [ "bucket", "theme", "history-field-fixture", { "name" => "history-field-fixture" } ],
        "reason" => "配置校验失败", "channel_id" => 57
      } ],
      "wechat.menu_publish" => [ "wechat", [ "history-array-fixture", { "reason" => "history-nested-fixture" } ] ]
    }
    records = payloads.to_h do |action, (category, details)|
      [ action, Log.create!(category: category, source: "admin", action: action, status: "failed",
        actor_type: "Admin", actor_id: admin.id, details: details) ]
    end

    get admins_operation_log_path(records.fetch("wechat.channel_qrcode_create"))
    assert_response :success
    assert_select "dt", text: "渠道编号"
    assert_select "dd", text: "57"
    assert_select "dt", text: "变更字段", count: 0
    assert_select "p", text: "其余详情已隐藏"
    assert_not_includes response.body, "history-reason-fixture"
    assert_not_includes response.body, "history-nested-fixture"

    get admins_operation_log_path(records.fetch("storage_settings.update"))
    assert_response :success
    assert_select "dd", text: "bucket"
    assert_select "dd", text: "配置校验失败"
    assert_select "dt", text: "渠道编号", count: 0
    assert_not_includes response.body, "history-field-fixture"

    get admins_operation_log_path(records.fetch("wechat.menu_publish"))
    assert_response :success
    assert_select "p", text: "历史详情已隐藏"
    assert_not_includes response.body, "history-array-fixture"
    assert_not_includes response.body, "history-nested-fixture"
    records.each { |action, record| assert_equal payloads.fetch(action).last, record.reload.details }
  end

  test "date and result filters and pagination preserve the authorized list" do
    admin = Admin.create!(username: "op", role: "operator")
    other = Admin.create!(username: "cs", role: "customer_service")
    record = ->(actor, status) { Log.record!(category: "security", action: "admin.password", actor: actor, status: status) }
    day = Date.new(2026, 11, 18)
    travel_to(day.in_time_zone) do
      @first = record.call(admin, "failed")
      19.times { record.call(admin, "failed") }
    end
    travel_to(day.tomorrow.in_time_zone.end_of_day) do
      @last = record.call(admin, "failed")
      record.call(admin, "success")
      record.call(other, "failed")
    end
    travel_to((day + 2).in_time_zone) { record.call(admin, "failed") }
    travel_to(day.yesterday.in_time_zone.end_of_day) { record.call(admin, "failed") }

    login(admin)
    filters = { date_range: "#{day} – #{day.tomorrow}", status: "failed", operation: "admin.password" }
    assert_no_difference "Log.count" do
      get admins_operation_logs_path, params: filters
      assert_response :success
      assert_select "input[name=date_range][data-bs-selection-mode=multiple-ranged][value=?]", filters[:date_range]
      assert_select "tbody tr", count: 20
      assert_select "tbody tr:first-child td", text: "##{@last.id}"
      get css_select("nav[aria-label=列表分页] a").find { |link| link.text == "下一页" }["href"]
      assert_select "tbody tr", count: 1
      assert_select "tbody a[href=?]", admins_operation_log_path(@first, filters.merge(page: 2))
      get css_select("tbody a").first["href"]
      assert_select "a[href=?]", admins_operation_logs_path(filters.merge(page: 2)), text: /返回列表/
    end
  end

  test "service and point details keep labels beside values and put the operation time last" do
    root = create_authorized_admin!(username: "log_layout_root")
    login(root)
    service = Log.create!(category: "catalog", source: "admin", action: "service.save", status: "success", actor_type: "Admin",
      actor_id: root.id, target_type: "Service", target_id: 1, ip_address: "127.0.0.1", request_id: "f29da08c-4395-4ee8-839d-3642f5519733",
      details: { "reason" => "按院区实际耗时调整服务内容与收费说明", "version" => 3,
        "before" => { "name" => "门诊全程陪诊", "duration" => 240, "price" => 29_800, "requirements" => [ [ 1, 2 ] ] },
        "after" => { "name" => "门诊全程陪诊与取药代办（含检查报告领取及复诊预约协助）", "duration" => 300, "price" => 36_800, "requirements" => [ [ 1, 2 ], [ 3 ] ] } })
    get admins_operation_log_path(service)
    assert_response :success
    assert_select ".card-body > .admin-detail-fields > .admin-detail-field:last-child dt", "操作时间"
    assert_select ".list-group-item dl" do
      assert_select "div.d-flex > dt", text: "修改前"
      assert_select "div.d-flex > dd", text: "门诊全程陪诊"
    end
    assert_select ".list-group-item [aria-label=查看条件组说明]", 1
    points = Log.create!(category: "points", source: "admin", action: "points.adjust", status: "success", actor_type: "Admin",
      actor_id: root.id, target_type: "User", target_id: User.create!(platform: "wechat").id,
      details: { "operation_id" => 1234567890, "delta" => -1500, "balance" => 98_765_432, "correction_id" => 42 })
    get admins_operation_log_path(points)
    assert_response :success
    assert_select ".admin-detail-field dt", "本次纠正"
    assert_select ".admin-detail-field dt + dd", text: /-1500/
    assert_select ".admin-detail-field dt + dd", text: /98765432/
    assert_select ".admin-detail-field dt + dd", text: /原操作 #42.*本次 #1234567890/m
  end

  test "system records tell an empty log from a filter with no match" do
    login(create_authorized_admin!(username: "system_log_root"))
    get admins_system_logs_path
    assert_select ".empty-title", "暂无系统记录"
    get admins_system_logs_path, params: { status: "failed" }
    assert_select ".empty-title", "没有符合条件的系统记录"
    Log.record!(source: "console", category: "security", action: "admin.create")
    Log.record!(source: "system", category: "payment", action: "wechat_pay.gateway_error", status: "failed",
      details: { "reason" => "微信支付网关返回了无法识别的应答" })
    get admins_system_logs_path
    assert_select "tbody tr", 2
  end

  private

  def login(admin)
    reset!
    post admin_session_path, params: { admin: { username: admin.username, password: "123456" } }
    assert_redirected_to admins_root_path
  end
end
