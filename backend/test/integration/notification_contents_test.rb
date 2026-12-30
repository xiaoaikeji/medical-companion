require "test_helper"
require "sidekiq/testing"
require_relative "../support/wechat_http_test"

class NotificationContentsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include WechatHttpTest

  setup do
    install_wechat_stubs
    @account = App.create!(provider: "wechat", appid: "wxActivity")
  end
  teardown { remove_wechat_stubs }

  def input(texts) = texts.each_with_index.map { |text, i| { id: "text_#{i}", type: "text", content: { text: text } } }

  test "switching a notice from the list keeps its event and page" do
    sign_in create_authorized_admin!(username: "notice_status")
    event = Notifications::EventCatalog.group_labels.keys.first
    row = GroupNoticeTemplate.create!(name: "运营提醒", event: event, messages: input([ "请核对预约信息" ]))
    get admins_group_notices_path(event: event)
    assert_select "form[action=?]", enable_admins_group_notice_path(row, event: event)
    context = { event: event, page: 2 }
    patch enable_admins_group_notice_path(row, context)
    assert_redirected_to admins_group_notices_path(context)
    assert row.reload.enabled?
    patch disable_admins_group_notice_path(row, context)
    assert_redirected_to admins_group_notices_path(context)
    assert_not row.reload.enabled?
  end

  test "a filtered notice list resets from the header and the editor can be cancelled" do
    sign_in create_authorized_admin!(username: "notice_layout")
    event = Notifications::EventCatalog.group_labels.keys.first
    row = GroupNoticeTemplate.create!(name: "运营提醒", event: event, messages: input([ "请核对预约信息" ]))
    get admins_group_notices_path
    assert_select "main a", text: "重置筛选", count: 0
    get admins_group_notices_path(event: event)
    assert_select ".page-header a[href=?]", admins_group_notices_path, text: "重置筛选"
    assert_select "main a", text: "重置筛选", count: 1
    get edit_admins_group_notice_path(row, event: event, page: 2)
    assert_select ".card-footer a[href=?]", admins_group_notices_path(event: event, page: 2), text: "取消"
  end
  test "each group event can preview and save the text supplied by its new template form" do
    sign_in create_authorized_admin!(username: "notice_editor")

    Notifications::EventCatalog.group_labels.each do |event, label|
      get new_admins_group_notice_path(event: event)
      assert_response :success
      messages = JSON.parse(css_select("[data-reply-editor]").sole["data-reply"]).fetch("messages")
      payload = { notification_content: { name: label, messages: messages } }

      post preview_admins_group_notices_path(event: event), params: payload, as: :json
      assert_response :success
      preview = response.parsed_body.fetch("texts").join
      assert_predicate preview, :present?
      assert_match(/\A【[^\n]+】\n-+\n/, preview)
      post admins_group_notices_path(event: event), params: payload, as: :json
      assert_response :success
      template = GroupNoticeTemplate.find_by!(event: event, name: label)
      assert_equal messages.pluck("content"), template.messages.pluck("content")
      assert_not template.enabled?
    end
  end

  test "通用入口接收业务数据并固定替换结果，重复登记沿用原记录" do
    target = Notifications::Channels::WecomGroup.target("demo-content-group-a")
    rows = input([ "活动：{activity_name}，时间：{starts_at}" ])
    attributes = { event: "activity_start", subject: @account, target: target, messages: rows, idempotency_key: "activity:1" }
    Sidekiq.testing!(:fake) do
      row = Notifications.dispatch(**attributes, data: { activity_name: "第一场", starts_at: Time.zone.local(2026, 11, 28, 14) })
      assert_equal "活动：第一场，时间：2026-11-28 14:00:00", row.messages.first.dig("content", "text")
      duplicate = Notifications.dispatch(**attributes, data: { activity_name: "后来修改", starts_at: Time.current })
      assert_equal row.id, duplicate.id
      assert_equal row.messages, duplicate.messages
      assert_no_difference("Notification.count") do
        assert_raises(Notifications::Error) { Notifications.dispatch(**attributes.merge(idempotency_key: "missing"), data: { activity_name: "缺时间" }) }
      end
    end
  end

  test "超长业务数据按企微字节上限拆条，顺序和去重键稳定" do
    target = Notifications::Channels::WecomGroup.target("local-test-activity-group")
    text = "群通知" * 500
    Sidekiq.testing!(:fake) do
      task = Notifications.dispatch(event: "activity_start", subject: @account, target: target,
        messages: input([ "{activity_name}", "下一条" ]), idempotency_key: "activity:long", data: { activity_name: text, starts_at: Time.current })
      parts = task.messages.map { |m| m.dig("content", "text") }
      assert parts.all? { |part| part.valid_encoding? && part.bytesize <= 2048 }
      assert_equal text + "下一条", parts.join
    end
  end
end
