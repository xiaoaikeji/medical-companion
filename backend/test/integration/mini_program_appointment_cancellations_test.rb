require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class MiniProgramAppointmentCancellationsTest < ActionDispatch::IntegrationTest
  include AppointmentService

  setup do
    @values[:service_version] = @service.lock_version
  end

  test "the original buyer can close coordination across apps without charging or exposing a private reason" do
    @row = record(@a, "waiting", at: @at + 11.hours, accept_coordination: true)
    body = { version: version, reason: "time", note: "复诊时间调整" }
    receipt = send_cancel(body, app: @apps.last)
    assert_equal %w[[FILTERED] [FILTERED]], request.filtered_parameters.values_at("reason", "note")
    assert_equal "cancelled", receipt["state"]
    assert_equal body[:note], @row.reload.cancellation["note"]
    assert_equal receipt, send_cancel(body)
    send_cancel(body.merge(reason: "price"), :conflict)
    send_cancel(body.merge(note: "另一个说明"), :conflict)
    assert_empty @row.reload.refund_items
    assert_equal 1, event_count("cancel_requested")
    assert_equal 1, event_count("cancel_confirmed")
  end

  test "unattempted cash closes once and releases only its own hold" do
    grant_points(500)
    coupon = voucher
    @row = submit(choice: "coupon", coupon_id: coupon.id, use_points: true)
    body = { version: version, reason: "price" }
    receipt = send_cancel(body)
    assert_equal "cancelled", receipt["state"]
    assert_equal receipt, send_cancel(body)
    assert_equal "available", coupon.reload.state
    assert_equal 0, Points::Book.read(@buyer).held
    assert_equal "released", @row.reload.assignment.dig("hold", "status")
    assert_equal 1, PointOperation.where(kind: "release").count
  end

  test "an uncertain close is not a cancellation and a later verified close releases the reservation" do
    grant_points(500)
    coupon = voucher
    @row = submit(choice: "coupon", coupon_id: coupon.id, use_points: true)
    start(@row)
    channel = "USERPAYING"
    depth = Order.connection.open_transactions
    stub_query(@row) do
      assert_equal depth, Order.connection.open_transactions
      assert @row.reload.payment["closing"]
      data(@row, state: channel)
    end
    body = { version: version, reason: "staff" }
    receipt = send_cancel(body)
    assert_equal "closing", receipt["state"]
    assert_nil receipt["closed_at"]
    assert_equal "held", coupon.reload.state
    assert_equal 500, Points::Book.read(@buyer).held
    channel = "CLOSED"
    final = send_cancel(body)
    assert_equal "cancelled", final["state"]
    assert_equal receipt["requested_at"], final["requested_at"]
    assert_equal 0, Points::Book.read(@buyer).held
    assert_equal "available", coupon.reload.state
    assert_equal 1, event_count("cancel_requested")
  end

  test "receipt during closing records one refund for review and never promises a payout" do
    @row = submit
    start(@row)
    stub_query(@row) { data(@row) }
    body = { version: version, reason: "unneeded" }
    receipt = send_cancel(body)
    assert_equal "cancelled", receipt["state"]
    assert_equal receipt, send_cancel(body)
    assert_equal [ "paid", "processing", 0 ], @row.reload.values_at(:payment_status, :refund_status, :refunded)
    assert_equal @row.paid, @row.refund_items.sole["amount_cents"]
    assert_equal 1, event_count("cancel_confirmed")
    assert_empty MarketingEvent.where(kind: "checkout", action: "refund")
  end

  test "a disabled session after the payment query cannot receive even a partial receipt" do
    @row = submit
    start(@row)
    stub_query(@row) do
      @identity.update!(status: "disabled")
      data(@row, state: "USERPAYING")
    end
    send_cancel({ version: version, reason: "other" }, :forbidden)
    assert_not_includes response.body, @row.order_no
    assert_equal "pending_payment", @row.reload.status
    assert @row.payment["closing"]
    assert_equal 1, event_count("cancel_requested")
  end

  test "a covered service remains protected against stale, cross-account and forged requests" do
    @row = booked
    old = version
    body = { version: old, reason: "other" }
    send_cancel(body, :unauthorized, headers: {})
    send_cancel(body, :unauthorized, app: @apps.last, headers: auth(@buyer, @apps.first))
    send_cancel(body, :not_found, headers: auth(@other, @apps.first))
    send_cancel(body, :not_found, app: @apps.last, headers: auth(@worker, @apps.last))
    send_cancel(body, :not_found, number: "invalid")
    send_cancel(body.merge(version: old - 1), :conflict)
    send_cancel(body.merge(note: "123-4567"), :conflict)
    [ {}, body.except(:reason), body.merge(version: old.to_s), body.merge(reason: "absent"), body.merge(note: nil),
      body.merge(user_id: @buyer.id), body.merge(coordination: true), body.merge(refund: true) ].each do |item|
      send_cancel(item, :bad_request)
    end
    assert_equal old, version
    assert_empty @row.cancellation
    assert_equal "cancelled", send_cancel(body)["state"]
    assert_empty @row.reload.refund_items
  end

  test "a started service and its supplement cannot use pre-service cancellation" do
    serving
    extra = reserve
    body = { version: version, reason: "time" }
    send_cancel(body, :not_found, number: extra.order_no)
    send_cancel(body, :conflict)
    assert_equal "in_service", @row.reload.status
    assert_empty @row.cancellation
  end

  private

  def event_count(action)
    Log.where(target_type: "Order", target_id: @row.id, action: "appointment.#{action}").count
  end

  def auth(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def send_cancel(body, status = :ok, app: @apps.first, number: @row.order_no, headers: auth(@buyer, app))
    post "/api/apps/wechat/#{app.appid}/appointments/#{number}/cancellation", params: body, headers: headers, as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    return unless status == :ok

    item = response.parsed_body
    assert_equal %w[closed_at number requested_at state version], item.keys.sort
    assert_equal [ number, version ], item.values_at("number", "version")
    assert_operator item["version"], :>, body[:version]
    %w[requested_at closed_at].each do |key|
      time = @row.cancellation[key]
      if time
        assert_equal Time.iso8601(time).utc.iso8601(3), item.fetch(key)
      else
        assert_nil item.fetch(key)
      end
    end
    item
  end
end
