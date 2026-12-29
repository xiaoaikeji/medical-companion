require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramComplaintMaterialsTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.zone.local(2026, 12, 13, 9) }
  include AppointmentService

  Cases = Appointments::Complaint
  Finish = Appointments::Completion

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 1 })
    @token = MiniProgramSession.issue!(@identity)[:token]
    @headers = { "Authorization" => "Bearer #{@token}" }
  end

  teardown do
    ActiveStorage::Blob.where(filename: "proof.bin").each { |blob| blob.service.delete(blob.key) }
  end

  test "two restricted photos remain on one case, each explicit read is checked and audited" do
    @row = booked
    body = details
    result = upload(body, [ jpg, png ])
    assert_equal [ 2, "pending", 1, version ], result.values_at("photo_count", "status", "complaint_version", "version")
    assert_equal({ "original" => true, "segments" => [] }, result["scope"])
    assert_equal [ "[FILTERED]", "[FILTERED]" ], request.filtered_parameters.values_at("payload", "photos")
    assert_equal %w[complaint_version no number photo_count scope status version], result.keys.sort
    assert_equal 2, @row.reload.complaint_photos_attachments.size
    assert_no_difference("Log.count") do
      assert_equal result, materials(result)
      assert_equal result, upload(body, [ jpg, png ])
    end
    assert_equal 2, @row.reload.complaint_photos_attachments.size
    assert_difference("Log.where(action: 'appointment.complaint_viewed').count", 2) do
      %w[image/jpeg image/png].each_with_index do |type, index|
        image = read_image(result, index + 1)
        assert_equal %w[complaint_version image_base64 image_type no number position status version], image.keys.sort
        assert_equal type, image["image_type"]
        assert_equal index + 1, image["position"]
        plain = Base64.strict_decode64(image.fetch("image_base64"))
        assert_equal type, Marcel::MimeType.for(StringIO.new(plain))
        refute_equal plain, @row.complaint_photos_attachments.order(:id)[index].blob.download
      end
    end
    refute_match(/proof.bin|complaint_input|attachment_ids|cover.jpg|storage.png|请核对|image_base64/, Log.pluck(:details).to_json)
    assert_equal result["version"], version
  end

  test "replay rejects different image bytes, order, count, original scope, key reuse and blank JSON photos" do
    @row = booked
    body = details
    claim = upload(body, [ jpg, png ])
    assert_no_difference([ "Log.count", "ActiveStorage::Blob.count" ]) do
      upload(body, [ png, jpg ], :conflict)
      upload(body, [ jpg, jpg ], :conflict)
      upload(body, [ jpg ], :conflict)
      upload(body.merge(type: "其他"), [ jpg, png ], :conflict)
      upload(body.merge(description: "不同说明"), [ jpg, png ], :conflict)
      submit_claim(body, :conflict)
      submit_claim(body.merge(photos: []), :bad_request)
      read_image(claim, 3, :not_found)
      read_image(claim, 0, :bad_request)
      read_image(claim.merge("version" => 0), 1, :conflict)
      read_image(claim.merge("complaint_version" => 2), 1, :conflict)
    end
    assert_equal claim, materials(claim)
  end

  test "a segment selection pauses only the affected segment and retries use the original case" do
    extra = completed_segment
    body = details.merge(scope: selection(extra))
    claim = upload(body, [ jpg ])
    assert_equal selection(extra.reload).deep_stringify_keys, claim["scope"]
    assert_equal [ extra.id ], @row.reload.details.dig("complaints", claim["no"], "row_ids")
    assert_equal "paused", extra.details.dig("commission", "status")
    assert_equal "pending", @row.details.dig("commission", "status")
    assert_equal claim, materials(claim)
    assert_equal claim, upload(body, [ jpg ])
    upload(body.except(:scope), [ jpg ], :conflict)
    upload(body.merge(scope: selection(extra, original: true)), [ jpg ], :conflict)
    assert_equal "image/jpeg", read_image(claim, 1)["image_type"]
    withdrawn = withdraw(claim)
    assert_equal "withdrawn", withdrawn["status"]
    assert_equal "withdrawn", extra.reload.details.dig("complaints", claim["no"], "status")
    assert_equal "withdrawn", materials(claim)["status"]
    read_image(claim, 1, :conflict)
    assert_equal "image/jpeg", read_image(withdrawn, 1)["image_type"]
    both = submit_claim(details("both").merge(scope: selection(extra, original: true)))
    assert_equal [ @row.id, extra.id ], @row.reload.details.dig("complaints", both["no"], "row_ids")
    assert_equal 0, both["photo_count"]
    assert_equal both, materials(both)
    assert_equal "paid", extra.reload.payment_status
    assert_empty extra.refund_items
  end

  test "a foreign, stale or malformed scope can neither pause the order nor attach a photo" do
    serving(cash: true)
    extra = settle(reserve, setup: false)
    body = details
    scope = selection(extra)
    entry = scope[:segments].sole
    other = booked(key: "tomorrow", at: @at.tomorrow)
    [ nil, {}, { original: false, segments: [] }, scope.merge(original: 1), scope.merge(row_ids: [ @row.id ]),
      scope.merge(segments: [ entry, entry ]), scope.merge(segments: [ entry.merge(number: @row.order_no) ]),
      scope.merge(segments: [ entry.merge(id: extra.id) ]), scope.merge(segments: [ entry.merge(version: "1") ]) ].each do |bad|
      submit_claim(body.merge(scope: bad), :bad_request)
    end
    assert_no_difference([ "ActiveStorage::Blob.count", "Log.count" ]) do
      upload(body.merge(scope: scope.merge(segments: [ entry.merge(version: entry[:version] + 1) ])), [ jpg ], :conflict)
      submit_claim(body.merge(scope: scope.merge(segments: [ entry.merge(number: "000000000000") ])), :not_found)
      upload(body.merge(scope: scope, version: other.lock_version), [ jpg ], :not_found, url: path(number: other.order_no))
      upload(body.merge(scope: scope), [ jpg ], :not_found, url: path(number: extra.order_no))
    end
    assert_nil extra.reload.details["complaints"]
    assert_nil @row.reload.details["complaints"]
  end

  test "the role, buyer, parent and complaint number are all required for each read" do
    @row = booked
    claim = upload(details, [ jpg ])
    another = booked(key: "tomorrow", at: @at.tomorrow)
    other = UserApp.for_app(@apps.first).find_by!(user: @other)
    denied = { "Authorization" => "Bearer #{MiniProgramSession.issue!(other)[:token]}" }
    assert_no_difference("Log.count") do
      materials(claim, :not_found, headers: denied)
      read_image(claim, 1, :not_found, headers: denied)
      read_image(claim, 1, :unauthorized, headers: {})
      read_image(claim.merge("no" => "000000000000"), 1, :not_found)
      read_image(claim, 1, :not_found, url: path(claim, number: another.order_no) + "/read")
      read_image(claim, 1, :unauthorized, url: path(claim, app: @apps.last) + "/read")
    end
    Taker.create!(user: @buyer, area: @area, nickname: "演示", name: "样本丁", phone: "13000000111", status: 4)
    role = MiniProgramRole.new(@identity.reload, @token)
    staff = role.switch!("staff", role.state[:role_version])
    headers = @headers.merge("X-Role-Version" => staff[:role_version])
    materials(claim, :conflict, headers: headers)
    read_image(claim, 1, :conflict, headers: headers)
    upload(details("extra"), [ jpg ], :conflict, headers: headers)
    assert_equal 1, @row.reload.complaint_photos_attachments.count
  end

  test "stale segment and loss of session between upload and commit both remove orphaned images" do
    serving(cash: true)
    extra = settle(reserve, setup: false)
    body = details.merge(scope: selection(extra))
    [ [ :conflict, -> { extra.touch } ], [ :unauthorized, -> { MiniProgramSession.new(@apps.first, @token).revoke! } ] ].each do |status, change|
      assert_no_difference([ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count", "Log.count" ]) do
        ActiveSupport::Notifications.subscribed(->(_event) { change.call }, "service_upload.active_storage") do
          upload(body.merge(scope: selection(extra.reload)), [ jpg ], status)
        end
      end
      assert_nil @row.reload.details["complaints"]
      assert_nil extra.reload.details["complaints"]
    end
  end

  test "upload validates type, temporary extension, total size, exact form and case read inputs" do
    @row = booked
    body = details
    upload(body, [ jpg, fixture_file_upload("storage.png", "image/jpeg") ], :unprocessable_content)
    upload(body, [ jpg ], :bad_request, other: { attachment_id: 9 })
    upload(body.to_json.sub("{", '{"key":"wrong",'), [ jpg ], :bad_request)
    oversized = jpg
    oversized.tempfile.truncate(10.megabytes)
    upload(body, [ oversized, png ], :unprocessable_content)
    assert_empty @row.reload.complaint_photos
    assert_empty @row.reload.details.fetch("complaints", {})
    tmp = Rack::Test::UploadedFile.new(png.path, "application/octet-stream", true, original_filename: "temporary.tmp")
    claim = upload(body, [ tmp ])
    assert_equal "image/png", read_image(claim, 1)["image_type"]
    get path(claim) + "?photo=1", headers: @headers
    assert_response :bad_request
    post path(claim) + "/read", headers: @headers, as: :json, params: read_params(claim, 1).merge(attachment_id: 1)
    assert_response :bad_request
    old = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "1"
    read_image(claim, 1, :unprocessable_content)
    upload(details("different"), [ jpg ], :unprocessable_content)
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "temporary JPEG, PNG and WebP images all keep their position and declared type" do
    @row = booked
    # A one-pixel white test image, without any external source.
    pixel = Base64.strict_decode64("UklGRiQAAABXRUJQVlA4IBgAAAAwAQCdASoBAAEAAgA0JaQAA3AA/vuUAAA=")
    files = [ jpg, png ].map { |file| Rack::Test::UploadedFile.new(file.path, "application/octet-stream", true, original_filename: "photo.tmp") }
    files << Rack::Test::UploadedFile.new(StringIO.new(pixel), "image/webp", true, original_filename: "photo.tmp")
    claim = upload(details, files)
    assert_equal 3, claim["photo_count"]
    assert_equal %w[image/jpeg image/png image/webp], (1..3).map { |i| read_image(claim, i)["image_type"] }
  end

  test "a switch to the staff role during upload cancels the original submission" do
    @row = booked
    Taker.create!(user: @buyer, area: @area, nickname: "演示", name: "样本丁", phone: "13000000111", status: 4)
    current = MiniProgramRole.new(@identity.reload, @token).state[:role_version]
    callback = ->(_event) { MiniProgramRole.new(@identity.reload, @token).switch!("staff", current) }
    assert_no_difference([ "ActiveStorage::Blob.count", "Log.count" ]) do
      ActiveSupport::Notifications.subscribed(callback, "service_upload.active_storage") do
        upload(details, [ jpg ], :conflict, headers: @headers.merge("X-Role-Version" => current))
      end
    end
    assert_equal "staff", MiniProgramRole.new(@identity.reload, @token).state[:role]
    assert_nil @row.reload.details["complaints"]
  end

  test "failed audit keeps both the complaint and read all or nothing" do
    @row = booked
    callback = ->(log) { raise Catalog::Error if log.action.start_with?("appointment.complaint_") }
    assert_no_difference([ "ActiveStorage::Blob.count", "Log.count" ]) do
      Log.set_callback(:create, :before, callback)
      upload(details, [ jpg ], :conflict)
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_empty @row.reload.complaint_photos
    assert_nil @row.details["complaints"]
    claim = upload(details, [ jpg ])
    assert_no_difference("Log.count") do
      Log.set_callback(:create, :before, callback)
      read_image(claim, 1, :conflict)
      refute response.parsed_body.key?("image_base64")
    ensure
      Log.skip_callback(:create, :before, callback)
    end
  end

  private

  def completed_segment
    serving(cash: true)
    extra = settle(reserve, setup: false)
    travel_to extra.scheduled_at
    enter(extra)
    travel 1.hour
    finish(extra)
    as_worker { Finish.submit!(@session, @row.id, **current(@row.reload)) }
    Finish.confirm!(@a, @row.id, version: version)
    extra.reload
  end

  def selection(row, original: false) = { original: original, segments: [ { number: row.order_no, version: row.lock_version } ] }
  def jpg = fixture_file_upload("cover.jpg", "image/jpeg")
  def png = fixture_file_upload("storage.png", "image/png")
  def details(key = "claim_1") = { version: version, key: key, type: "收费问题", description: "请核对加时段" }

  def path(claim = nil, app: @apps.first, number: @row.order_no)
    base = "/api/apps/wechat/#{app.appid}/appointments/#{number}/complaints"
    claim ? "#{base}/#{claim['no']}/materials" : base
  end

  def upload(payload, photos, status = :ok, url: path, headers: @headers, other: {})
    post url, headers: headers, params: { payload: payload.is_a?(String) ? payload : payload.to_json, photos: photos }.merge(other)
    checked(status)
  end

  def submit_claim(body, status = :ok)
    post path, headers: @headers, params: body, as: :json
    checked(status)
  end

  def withdraw(result)
    post path + "/withdraw", headers: @headers, params: result.slice("no", "version", "complaint_version"), as: :json
    checked(:ok)
  end

  def materials(result, status = :ok, headers: @headers)
    get path(result), headers: headers
    checked(status)
  end

  def read_params(result, position) = result.slice("version", "complaint_version").merge(position: position)

  def read_image(result, position, status = :ok, url: path(result) + "/read", headers: @headers)
    post url, headers: headers, params: read_params(result, position), as: :json
    checked(status)
  end

  def checked(status)
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/attachment_ids|row_ids|buyer_id|identity_id|user_id|cover\.jpg|storage\.png|proof\.bin|\/rails\/|complaint_input/, response.body)
    response.parsed_body unless response.body.empty?
  end
end
