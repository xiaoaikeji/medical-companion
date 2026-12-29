require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class MiniProgramStaffCompensationsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include Devise::Test::IntegrationHelpers

  setup do
    prepare_appointments
    arrival_setup
    @program = @apps.last
    @binding = UserApp.for_app(@program).find_by!(user: @worker)
    @token = MiniProgramSession.issue!(@binding).fetch(:token)
    @headers = enter(@token)
    @session = MiniProgramRole::StaffSession.new(app: @program, token: @token, role_version: @headers["X-Role-Version"])
    @route = "/api/apps/wechat/#{@program.appid}/staff/compensations"
  end

  test "discover only the accepted cancelled original, submit one encrypted file, retry and read a verified credit" do
    @row = booked(accept: false)
    hidden
    accept!
    hidden
    cancel!
    record = original
    assert_equal "available", record["status"]
    assert_equal record["attempt_no"], @row.cancellation["attempt_no"]
    assert_equal %w[accepted_at arrived_at attempt_no cancel_requested_at cancelled_at number status], record.keys.sort
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get @route, headers: @headers
    end
    assert_response :ok
    assert_equal({ "items" => [ record.slice("number", "status", "cancelled_at").merge("id" => @row.id) ],
      "next_before_id" => nil }, response.parsed_body)
    assert_difference("ActiveStorage::Blob.count", 1) { submit }
    assert_response :ok
    refute request.request_parameters.key?("_method")
    assert_equal [ "[FILTERED]", "[FILTERED]" ], request.filtered_parameters.values_at("journey", "reason")
    assert_equal "pending", response.parsed_body["status"]
    pending = response.parsed_body
    assert_equal %w[accepted_at arrived_at attempt_no cancel_requested_at cancelled_at departed_at number requested_at status], pending.keys.sort
    assert_equal pending, original
    assert_equal 0, @worker.reload.balance
    assert_equal 0, Fund.where(order: @row).count
    attachment = @row.reload.compensation_photos.sole
    assert_equal "application/octet-stream", attachment.blob.content_type
    assert_equal "proof.bin", attachment.filename.to_s
    refute_equal file.tempfile.read, attachment.blob.download
    assert_no_difference("ActiveStorage::Blob.count") { submit(reason: "重交也只回原进度", _method: "POST") }
    assert_response :ok
    assert_equal pending, response.parsed_body
    assert_equal 1, @row.reload.compensation_photos.count
    assert_equal 1, Log.where(action: "appointment.compensation_requested", target_id: @row.id).count
    refute_match(/搭乘地铁|行程受阻/, [ @row.details, Log.where(target_id: @row.id).pluck(:details) ].to_json)
    decide
    assert_equal 3000, @worker.reload.balance
    assert_equal 0, @buyer.reload.balance
    assert_equal 1, Fund.where(order: @row, user: @worker, kind: Fund::COMPENSATION, amount: 3000).count
    paid = original
    assert_equal [ "approved", 3000 ], paid.values_at("status", "amount_cents")
    refute paid.key?("reason")
    assert_no_difference("ActiveStorage::Blob.count") { submit }
    assert_equal paid, response.parsed_body
    assert_equal 1, Fund.where(order: @row).count
    @row.reload.compensation["amount_cents"] = 4000
    @row.update_column(:details, @row.details)
    get url, headers: @headers
    assert_response :conflict
  end

  test "the archived arrival and cancellation second is inclusive but does not approve payment" do
    arranged
    travel_to @at
    arrive!
    cancel!
    receipt = original
    assert_equal receipt["cancel_requested_at"], receipt["arrived_at"]
    submit(departed_at: stamp(@at + 1.second))
    assert_response :unprocessable_content
    submit(departed_at: stamp(@at + Rational(999, 1000)))
    assert_response :ok
    assert_equal "pending", original["status"]
    assert_empty Fund.where(order: @row)
    decide("rejected", nil)
    denied = original
    assert_equal [ "rejected", "原始凭证无法核实" ], denied.values_at("status", "reason")
    refute denied.key?("amount_cents")
    assert_empty Fund.where(order: @row)
    assert_equal 0, @worker.reload.balance
  end

  test "same accepted second and temporary WeChat filename are accepted after a verified absence" do
    arranged
    accepted = Time.iso8601(@row.assignment.fetch("accepted_at"))
    travel_to @at
    arrive!
    Arrival.contact!(@session, @row.id, **current(@row.reload), result: "unreachable")
    travel_to @at + 35.minutes
    Arrival.report!(@session, @row.id, **current(@row.reload))
    handle(@row.reload, "absent")
    @row.reload
    assert_equal "available", original["status"]
    submit(departed_at: stamp(accepted - 1.second))
    assert_response :unprocessable_content
    submit(departed_at: stamp(@at + 1.second))
    assert_response :unprocessable_content
    temporary = Rack::Test::UploadedFile.new(file.path, "application/octet-stream", true, original_filename: "wx-tmp.tmp")
    submit(departed_at: stamp(accepted.floor), photo: temporary)
    assert_response :ok
    assert_equal stamp(accepted.floor), original["departed_at"]
    assert_equal 1, @row.reload.compensation_photos.count
  end

  test "an invitation, a missing acceptance or an obsolete attempt cannot create a claim" do
    @row = booked(accept: false)
    cancel!
    hidden
    @at += 1.day
    arranged(key: "second")
    cancel!
    submit(attempt_no: "000000000000")
    assert_response :not_found
    Log.where(target_type: "Order", target_id: @row.id, action: "appointment.accepted").delete_all
    hidden
    submit
    assert_response :not_found
    get @route, headers: @headers
    assert_response :ok
    assert_empty response.parsed_body["items"]
    assert_equal 0, @row.reload.compensation_photos.count
  end

  test "only the live staff session for this actor, app and login can use the historical number" do
    arranged
    cancel!
    get url
    assert_response :unauthorized
    get url.sub(@program.appid, "wx0000000000000000"), headers: @headers
    assert_response :not_found
    get url.sub(@program.appid, @apps.first.appid), headers: @headers
    assert_response :unauthorized
    get url, headers: @headers.except("X-Role-Version")
    assert_response :conflict
    assert_equal "role_changed", response.parsed_body["code"]
    another = MiniProgramSession.issue!(@binding).fetch(:token)
    get url, headers: @headers.merge("Authorization" => "Bearer #{another}")
    assert_response :conflict
    post role_path("user"), params: { role_version: @headers.fetch("X-Role-Version") }, headers: @headers, as: :json
    assert_response :ok
    submit
    assert_response :conflict
    assert_equal "role_changed", response.parsed_body["code"]
    @headers = enter(@token)
    @taker.update!(status: 4)
    assert_equal "available", original["status"]
    submit
    assert_response :ok
    @taker.update!(user: @other)
    get url, headers: @headers
    assert_response :conflict
    new_binding = UserApp.create!(app: @program, user: @other, openid: SecureRandom.hex)
    replacement = enter(MiniProgramSession.issue!(new_binding).fetch(:token))
    get url, headers: replacement
    assert_response :not_found
    submit(headers: replacement)
    assert_response :not_found
    get @route, headers: replacement
    assert_empty response.parsed_body["items"]
    assert_equal 1, @row.reload.compensation_photos.count
  end

  test "loss of authorization between the upload and the final locked check purges the unused file" do
    arranged
    cancel!
    person = @taker
    revoke = ->(_blob) { person.update!(status: 3) }
    begin
      ActiveStorage::Blob.set_callback(:create, :after, revoke)
      assert_no_difference("ActiveStorage::Blob.count") { submit }
      assert_response :conflict
      assert_equal "role_changed", response.parsed_body["code"]
    ensure
      ActiveStorage::Blob.skip_callback(:create, :after, revoke)
    end
    assert_nil @row.reload.compensation
    assert_equal 0, @row.compensation_photos.count
    assert_equal 0, Log.where(action: "appointment.compensation_requested", target_id: @row.id).count
  end

  test "exact single-file multipart fields only, no number substitution, proof ids or extra query" do
    arranged
    cancel!
    [ "?user_id=1", "?before_id=01", "?before_id=1&before_id=2" ].each do |suffix|
      get @route + suffix, headers: @headers
      assert_response :bad_request
    end
    get url, headers: @headers, params: { attempt_no: @row.cancellation["attempt_no"] }
    assert_response :bad_request
    get url + ".json", headers: @headers
    assert_response :not_found
    post url, headers: @headers, as: :json, params: { photo: "old" }
    assert_response :bad_request
    [ { user_id: @worker.id }, { actor: "staff" }, { amount_cents: 1 }, { photo: [ file, file ] }, { photo: "old" },
      { attachment_id: "1" }, { attempt_no: "6" }, { departed_at: "2026-02-30T00:00:00.000Z" },
      { departed_at: "now" }, { departed_at: "2026-12-31T00:00:00" } ].each do |bad|
      submit(**bad)
      assert_response :bad_request
    end
    [ { journey: "" }, { reason: "13800000000" }, { journey: "a" * 301 }, { photo: fixture_file_upload("storage.png", "image/jpeg") } ].each do |bad|
      submit(**bad)
      assert_response :unprocessable_content
    end
    assert_nil @row.reload.compensation
    assert_empty @row.compensation_photos
  end

  private

  def role_path(target = nil)
    [ "/api/apps/wechat/#{@program.appid}/session/role", target ].compact.join("/")
  end

  def enter(token)
    headers = { "Authorization" => "Bearer #{token}" }
    get role_path, headers: headers
    assert_response :ok
    post role_path("staff"), headers: headers, params: response.parsed_body.slice("role_version"), as: :json
    assert_response :ok
    assert_equal "staff", response.parsed_body["role"]
    headers.merge("X-Role-Version" => response.parsed_body.fetch("role_version"))
  end

  def arranged(key: "accepted")
    @row = booked(accept: false, key: key)
    accept!
  end

  def accept!
    Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row), answer: :accept)
    @row.reload
  end

  def arrive!
    Arrival.check_in!(@session, @row.id, **current(@row), note: "已到大厅", missing: %w[location photo],
      reason: "室内定位失败，院内禁拍", place: "门诊服务台")
    @row.reload
    handle(@row, "approve", arrived_at: Time.iso8601(@row.fulfillment.fetch("submitted_at")))
    @row.reload
  end

  def cancel!
    travel_to @at
    @row = Appointments::Cancellation.request!(@b, @row.id, version: @row.reload.lock_version, reason: "time")
  end

  def decide(decision = "approved", amount = "30.00")
    Appointments::CompensationReview.call(@desk, @row.id, version: @row.reload.lock_version, decision: decision,
      amount: amount, reason: "原始凭证无法核实", checked: "1")
  end

  def file = fixture_file_upload("cover.jpg", "image/jpeg")
  def stamp(time) = time.utc.iso8601(3)
  def url = "#{@route}/#{@row.order_no}"

  def hidden
    get url, headers: @headers
    assert_response :not_found
    assert_empty response.body
  end

  def original
    get url, headers: @headers
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_private
    response.parsed_body
  end

  def submit(headers: @headers, **changes)
    params = { attempt_no: @row.cancellation["attempt_no"], departed_at: stamp(@at - 10.minutes),
      journey: "搭乘地铁", reason: "行程受阻", photo: file }.merge(changes)
    post url, params: params, headers: headers
    assert_private
  end

  def assert_private
    refute_match(/SPECIMEN|TEST-ONLY|1300000|王明华|郑小秋|青松医院|搭乘地铁|行程受阻|attachment|photo|file|user_id|taker_id|phone|profile|reference_cents|journey|application_reason|refund|role_version/, response.body)
  end
end
