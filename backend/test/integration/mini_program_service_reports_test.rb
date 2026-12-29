require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/mini_program_review_photos"

class MiniProgramServiceReportsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include MiniProgramReviewPhotos

  Flow = Appointments::Completion
  Report = Appointments::ServiceReport
  TEXT = "已完成窗口办理，材料已当面交还"
  READ = "appointment.service_report_read"
  PHOTO = "appointment.service_report_photo_read"

  setup do
    prepare_review
    @patient.update!(relationship: "父亲", phone: nil)
    travel_to @at + 10.minutes
    Arrival.check_in!(@session, @row.id, **current(@row.reload), note: "现场说明", location: { lat: 30, lng: 120 }, photo: jpg)
    verify(@row.reload, read_code(@row))
    travel_to @at + 5.hours
  end

  test "the original buyer can read a work report for a parent without a login, before and after confirmation" do
    read_report(:not_found)
    submit(files: [ jpg, png ])
    assert_equal "unverified", status_for(legacy: true).fetch("access")
    assert_no_queries_match(/FROM "active_storage_blobs"/) do
      assert_equal "service_report", status_for.fetch("access")
    end
    assert_empty reads
    before = @row.reload.attributes
    summary = read_report
    assert_equal({ "number" => @row.order_no, "version" => version, "feedback" => TEXT, "photo_count" => 2 }, summary)
    assert_equal summary, read_report
    assert_equal %w[base64 content_type number position version], read_photo(1).keys.sort
    assert_equal "image/jpeg", read_photo(1).fetch("content_type")
    picture = read_photo(2)
    assert_equal [ 2, "image/png" ], picture.values_at("position", "content_type")
    assert Base64.strict_decode64(picture["base64"]).start_with?("\x89PNG".b)
    assert_equal before, @row.reload.attributes
    assert_equal [ READ, READ, PHOTO, PHOTO, PHOTO ], reads.order(:id).pluck(:action)
    reads.each do |log|
      assert_equal [ "user", @buyer.id, "Order", @row.id, "success" ], log.values_at(:source, :actor_id, :target_type, :target_id, :status)
      assert_equal({ "order_no" => @row.order_no }, log.details)
    end
    refute_includes @row.details.to_json, TEXT
    assert_raises(Patients::Denied) { Flow.feedback(@a, @row.id, version: version) }
    assert_empty Log.where(action: "appointment.feedback_read")
    previous = version
    Flow.confirm!(@a, @row.id, version: previous)
    read_report(:conflict, body: { version: previous })
    read_photo(1, :conflict, body: { version: previous, position: 1 })
    assert_equal TEXT, read_report.fetch("feedback")
    assert_equal picture["base64"], read_photo(2).fetch("base64")
  end

  test "a verified second app may use its own session only for the same buyer, never a worker or a similar profile" do
    submit(files: [ jpg ])
    read_report(:unauthorized, headers: {})
    read_photo(1, :unauthorized, app: @channel)
    read_report(:not_found, headers: buyer_headers(@other))
    @foreign.update!(relationship: "父亲")
    read_photo(1, :not_found, headers: buyer_headers(@other))
    read_report(:not_found, number: "000000000001")
    read_photo(1, :not_found, number: "bad")
    read_report(:conflict, app: @channel, headers: @staff_headers)
    read_photo(1, :conflict, headers: @buyer_headers.merge("X-Role-Version" => "changed"))
    assert_empty reads
    binding = UserApp.for_app(@channel).find_by!(user: @buyer)
    token = MiniProgramSession.issue!(binding).fetch(:token)
    header = { "Authorization" => "Bearer #{token}" }
    get route("session/role"), headers: header
    assert_response :ok
    header["X-Role-Version"] = response.parsed_body.fetch("role_version")
    assert_equal TEXT, read_report(app: @channel, headers: header).fetch("feedback")
    assert_equal 1, read_photo(1, app: @channel, headers: header).fetch("position")
    MiniProgramSession.new(@channel, token).revoke!
    read_photo(1, :unauthorized, app: @channel, headers: header)
    @buyer.update!(status: "disabled")
    read_report(:forbidden)
    assert_equal 2, reads.count
  end

  test "client switches cannot mark submissions or claim a grant, and copied document numbers are rejected" do
    submit(status: :bad_request, extra: { authorized: true })
    submit(status: :bad_request, extra: { Report::STAMP => "1" })
    submit(status: :conflict, text: "测试号码 SPECIMEN-X234")
    submit(status: :conflict, text: "123456789012345678")
    submit(status: :conflict, text: "请联络１３９ ００００ １２３４")
    submit(status: :conflict, text: "请核实 SPECIMEN X ２３４")
    submit(status: :conflict, text: "测试号码 TEST-ONLY-91", files: [ png ])
    assert_equal "in_service", @row.reload.status
    assert_empty @row.feedback_photos_attachments
    submit
    assert_equal 0, read_report.fetch("photo_count")
    read_photo(1, :not_found)
    read_report(:bad_request, body: { version: version, patient_id: @patient.id })
    read_report(:bad_request, body: { version: version, authorized: true })
    read_report(:bad_request, body: { version: version, position: nil })
    read_report(:bad_request, suffix: "?photo=1")
    [ 0, -1, 0.5, "1", 2**53 ].each { |position| read_photo(position, :bad_request) }
    read_photo(1, :bad_request, body: { version: version, attachment_id: 1 })
    read_report(:bad_request, body: { version: 1.0 })
    get route(endpoint + "/read", @apps.first), headers: @buyer_headers
    assert_response :not_found
    post route(endpoint + "/read", @apps.first), params: "{\"version\":1,\"version\":#{version}}",
      headers: @buyer_headers.merge("Content-Type" => "application/json")
    assert_response :bad_request
    %w[scope=patient scope=service_report&scope=service_report scope=service_report&app=other].each do |query|
      get route("#{endpoint}/status?#{query}", @apps.first), headers: @buyer_headers
      assert_response :bad_request
    end
    assert_equal 1, reads.count
  end

  test "legacy submission and arbitrary order flags are never treated as current work reports" do
    Flow.submit!(@session, @row.id, **current(@row.reload), feedback: TEXT, photos: [ jpg ])
    assert_equal "unverified", status_for.fetch("access")
    read_report(:not_found)
    read_photo(1, :not_found)
    @row.reload
    @row.update_column(:details, @row.details.deep_merge("fulfillment" => { Report::STAMP => "yes", "authorized" => true }))
    assert_equal "unverified", status_for.fetch("access")
    read_report(:not_found)
    read_photo(1, :not_found)
    assert_empty reads
  end

  test "a new image-only report returns no invented text, and the earlier check-in is not a feedback picture" do
    submit(files: [ png ], text: nil)
    summary = read_report
    assert_nil summary["feedback"]
    assert_equal 1, summary["photo_count"]
    assert_equal "image/png", read_photo(1).fetch("content_type")
    read_photo(2, :not_found)
    source = @row.reload.arrival_photos_attachments.sole
    @row.update_column(:details, @row.details.deep_merge("fulfillment" => { "feedback_photo_ids" => [ source.id ] }))
    read_photo(1, :not_found)
    assert_equal 2, reads.count
  end

  test "an optional skip has no work report to open" do
    submit(text: "\u200b ")
    assert_equal [ "skipped", "not_applicable" ], status_for.values_at("status", "access")
    read_report(:not_found)
    read_photo(1, :not_found)
    assert_empty reads
  end

  test "an interrupted service is not a submitted work report" do
    Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "示例中断")
    read_report(:not_found)
    read_photo(1, :not_found)
    assert_empty reads
  end

  test "an altered purpose, report, photo order, assignment, lost profile or switched account cannot release old content" do
    submit(files: [ png, jpg ])
    original = @row.reload.details
    [ { Report::STAMP => nil }, { Report::STAMP => true }, { "feedback" => "invalid" },
      { "feedback_photo_ids" => @row.fulfillment.fetch("feedback_photo_ids").reverse },
      { "attempt_no" => "000000000003" }, { "completion_events" => [] } ].each do |change|
      @row.update_column(:details, original.deep_merge("fulfillment" => change))
      read_report(:not_found)
      read_photo(1, :not_found)
    end
    @row.update_column(:details, original)
    @patient.update_column(:deleted_at, Time.current)
    read_report(:not_found)
    read_photo(1, :not_found)
    assert_empty reads
  end

  test "the report purpose cannot be copied to an independent order for the same buyer and profile" do
    submit(files: [ jpg ])
    original = @row.reload
    @at += 1.day
    @values[:patient_version] = @patient.reload.lock_version
    @row = booked(at: @at, key: "repeat")
    travel_to @at + 10.minutes
    confirmed(@row)
    verify(@row, read_code(@row))
    travel_to @at + 5.hours
    submit(text: "第二单工作说明", files: [ png ])
    assert_equal "第二单工作说明", read_report["feedback"]
    @row.reload
    copied = original.fulfillment.slice(Report::STAMP, "feedback")
    @row.update_column(:details, @row.details.deep_merge("fulfillment" => copied))
    assert_equal "unverified", status_for.fetch("access")
    read_report(:not_found)
    read_photo(1, :not_found)
    assert_equal 1, reads.count
  end

  test "a failed audit or unavailable original does not leave a success or return bytes" do
    submit(files: [ jpg ])
    failure = ->(log) { raise ActiveRecord::RecordNotSaved if log.action.in?([ READ, PHOTO ]) }
    begin
      Log.set_callback(:create, :after, failure)
      read_report(:not_found)
      read_photo(1, :not_found)
    ensure
      Log.skip_callback(:create, :after, failure)
    end
    assert_empty reads
    @row.reload.feedback_photos_attachments.sole.blob.update_column(:key, SecureRandom.hex(20))
    read_photo(1, :not_found)
    assert_empty reads
  end

  private

  def endpoint(number = @row.order_no) = "appointments/#{number}/feedback"
  def reads = Log.where(target_id: @row.id, action: [ READ, PHOTO ])

  def submit(files: [], text: TEXT, status: :ok, extra: {})
    body = { version: version, feedback: text }.merge(extra)
    address = route("staff/appointments/#{@row.order_no}/#{attempt}/completion")
    if files.empty?
      post address, params: body, headers: @staff_headers, as: :json
    else
      post address, params: { payload: body.to_json, photos: files }, headers: @staff_headers
    end
    assert_response status
    assert_not_includes response.body, TEXT
    assert_no_match(/SPECIMEN|TEST-ONLY|123456789012345678|buyer_service_report_v1|photo_ids|base64/, response.body)
  end

  def status_for(legacy: false)
    suffix = legacy ? "" : "?scope=service_report"
    get route("#{endpoint}/status#{suffix}", @apps.first), headers: @buyer_headers
    assert_response :ok
    assert_equal %w[access number required status version], response.parsed_body.keys.sort
    response.parsed_body
  end

  def read_report(status = :ok, **args) = read(status, **args)
  def read_photo(position, status = :ok, body: nil, **args) = read(status, photo: true, body: body || { version: version, position: position }, **args)

  def read(status, photo: false, app: @apps.first, headers: @buyer_headers, body: { version: version }, number: @row.order_no, suffix: "")
    path = endpoint(number) + (photo ? "/photos/read" : "/read") + suffix
    assert_no_queries_match(/SELECT\s+(?:"patients"\.\*|[^;]*"(?:id_number|insurance_number)")\s+FROM\s+"patients"/i) do
      post route(path, app), params: body, headers: headers, as: :json
    end
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_no_match(/现场说明|SPECIMEN|TEST-ONLY|attachment|photo_ids|taker_id|user_id|location|address|phone|病历|buyer_service_report|proof.bin|cover.jpg/, response.body)
    if status == :ok
      assert_includes response.headers["Cache-Control"], "private"
      assert_nil response.headers["ETag"]
      assert_nil response.headers["Location"]
    else
      assert_not_includes response.body, TEXT
      assert_not_includes response.body, "base64"
    end
    response.parsed_body unless response.body.empty?
  end
end
