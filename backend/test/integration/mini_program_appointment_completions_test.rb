require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class MiniProgramAppointmentCompletionsTest < ActionDispatch::IntegrationTest
  include AppointmentService
  Flow = Appointments::Completion

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
  end

  test "early agreement stays in service, only a separate confirmation after submission completes and settles once" do
    serving(cash: true)
    old = version
    deadline = ledger.expected_end
    send_action(:confirm, :conflict)
    assert_equal old, version
    body = send_action(:early_agreement, :success, app: @apps.last)
    assert_equal({ "number" => @row.order_no, "state" => "in_service", "version" => version,
      "early_agreed_at" => Time.current.utc.iso8601(3), "expected_end_at" => deadline.utc.iso8601(3) }, body)
    assert_operator version, :>, old
    send_action(:early_agreement, :conflict, params: { version: old })
    send_action(:confirm, :conflict)
    assert_nil @row.reload.completed_at
    assert_nil @row.details["commission"]
    assert_equal 1, event_count("early_agreed")
    travel 1.minute
    submit_end
    old = version
    send_action(:early_agreement, :conflict)
    body = send_action(:confirm, :success)
    assert_equal({ "number" => @row.order_no, "state" => "completed", "version" => version,
      "completed_at" => Time.current.utc.iso8601(3), "review_due_at" => (Time.current + 15.days).utc.iso8601(3) }, body)
    assert_operator version, :>, old
    assert_equal 23840, @row.details.dig("commission", "cents")
    send_action(:confirm, :conflict, params: { version: old })
    send_action(:confirm, :conflict)
    AppointmentCompletionWorker.new.perform
    assert_equal 1, event_count("confirmed")
    assert_equal 1, MarketingEvent.where(number: @row.order_no, action: "complete").count
  end

  test "only the original buyer with a current grant can consent or confirm" do
    serving
    deny_others(:early_agreement)
    travel_to @at + 5.hours
    send_action(:early_agreement, :conflict)
    submit_end
    deny_others(:confirm)
    send_action(:confirm, :success, app: @apps.last)
    assert_equal "confirmed", @row.reload.fulfillment["completion_method"]
  end

  test "strict body, no query overrides and no supplement number" do
    serving
    extra = reserve
    old = version
    %i[early_agreement confirm].each do |action|
      [ {}, { version: nil }, { version: old.to_s }, { version: old.to_f }, { version: -1 }, { version: 2**53 },
        { version: old, user_id: @buyer.id }, { version: old, feedback: "不可代替服务方提交" } ].each do |params|
        send_action(action, :bad_request, params: params)
      end
      send_action("#{action}?version=#{old}", :bad_request)
      send_action(action, :not_found, number: extra.order_no)
      send_action(action, :not_found, number: "bad")
    end
    assert_equal old, version
  end

  test "a complaint pauses confirmation and invalidates the old version on resumption" do
    serving
    travel_to @at + 5.hours
    submit_end
    change_case("submitted_at")
    paused = version
    send_action(:confirm, :conflict)
    assert_equal paused, version
    assert_nil @row.completed_at
    change_case("withdrawn_at")
    send_action(:confirm, :conflict, params: { version: paused })
    send_action(:confirm, :success)
    assert_equal 1, event_count("confirmed")
  end

  test "neither action can bypass a termination investigation" do
    serving
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
    old = version
    send_action(:early_agreement, :conflict)
    send_action(:confirm, :conflict)
    assert_equal old, version
    assert_nil @row.completed_at
  end

  test "inconsistent original submission cannot commit completion or its effects" do
    serving(cash: true)
    travel_to @at + 5.hours
    submit_end
    @row.fulfillment["completion_submitted_at"] = (Time.current - 1.minute).iso8601(6)
    @row.save!
    snapshot = @row.reload.attributes
    send_action(:confirm, :conflict)
    assert_equal snapshot, @row.reload.attributes
    assert_equal 0, event_count("confirmed")
    assert_empty MarketingEvent.where(number: @row.order_no, action: "complete")
  end

  private

  def auth(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def send_action(step, status, app: @apps.first, number: @row.order_no, headers: auth(@buyer, app), params: { version: version })
    post "/api/apps/wechat/#{app.appid}/appointments/#{number}/completion/#{step}", params: params, headers: headers, as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_empty response.body if status == :not_found
    response.parsed_body if status == :success
  end

  def deny_others(step)
    old = version
    send_action(step, :unauthorized, headers: {})
    send_action(step, :unauthorized, app: @apps.last, headers: auth(@buyer, @apps.first))
    send_action(step, :not_found, headers: auth(@other, @apps.first))
    send_action(step, :not_found, app: @apps.last, headers: auth(@worker, @apps.last))
    assert_equal old, version
  end

  def event_count(action)
    Log.where(target_type: "Order", target_id: @row.id, action: "appointment.#{action}").count
  end

  def submit_end
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload), feedback: "仅供双方核对的服务反馈") }
    @row.reload
  end

  def change_case(field)
    @row.with_lock do
      ((@row.details["complaints"] ||= {})["a"] ||= {})[field] = Time.current.iso8601(6)
      @row.save!
      Flow.recheck!(@row.id)
    end
    @row.reload
  end
end
