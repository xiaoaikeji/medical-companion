require "test_helper"
require_relative "../support/mini_program_review_photos"

class MiniProgramReviewPhotosTest < ActionDispatch::IntegrationTest
  include MiniProgramReviewPhotos

  setup do
    prepare_review
    complete_review_order
  end

  test "new pictures are private and pending, an exact retry cannot change or duplicate their contents" do
    body = draft(uploads: 2).merge(content: "内部记录")
    receipt = nil
    assert_difference("ActiveStorage::Blob.count", 2) { receipt = photo_request(buyer_path, body, [ jpg, png ]) }
    assert_equal %w[issues number photo_count review_version status version], receipt.keys.sort
    assert_equal [ 2, 1, "待检测", [] ], receipt.values_at("photo_count", "review_version", "status", "issues")
    assert_equal [ "[FILTERED]", "[FILTERED]" ], request.filtered_parameters.values_at("payload", "photos")
    assert_equal :pending, Appointments::ReviewDetection.dispatch(review.id)
    assert_empty Appointments::Reviews.public_entries(@taker.id)
    assert_equal 3, review.current["checks"].size
    review.photos_attachments.each do |attachment|
      assert_equal "application/octet-stream", attachment.blob.content_type
      assert_equal "proof.bin", attachment.blob.filename.to_s
      refute_equal jpg.tempfile.read, attachment.blob.download
    end
    assert_no_difference([ "Review.count", "Log.count", "ActiveStorage::Blob.count" ]) do
      assert_equal receipt, photo_request(buyer_path, body, [ jpg, png ])
      photo_request(buyer_path, body, [ png, jpg ], status: :conflict)
      photo_request(buyer_path, body.merge(rating: 3), [ jpg, png ], status: :conflict)
      photo_request(buyer_path, body.merge(content: "其他"), [ jpg, png ], status: :conflict)
      photo_request(buyer_path, draft("different", count: 2), [ jpg ], status: :conflict)
    end
    scan(1, "pass", "pass", "pass")
    assert_equal "已公开", photo_request(buyer_path, body, [ jpg, png ])["status"]
    assert_equal 1, Log.where(action: "appointment.review_added").count
    refute_includes Log.where(target_id: @row.id).pluck(:details).to_json, "内部记录"
  end

  test "replace the rejected second image without dropping the first and preserve the single public edit" do
    original = draft(uploads: 2)
    photo_request(buyer_path, original, [ jpg, png ])
    old = review.current.fetch("photos")
    scan(1, "pass", "reject")
    assert_equal [ "第 2 张图片" ], photo_request(buyer_path, original, [ jpg, png ])["issues"]
    change = draft("fix", count: 2, keep: [ 1 ])
    photo_request(buyer_path, change.merge(keep: [ 2 ]), [ jpg ], status: :conflict)
    photo_request(buyer_path, change.merge(photo_count: 1), [ jpg ], status: :conflict)
    saved = photo_request(buyer_path, change, [ jpg ])
    assert_equal [ "待检测", 2, 2 ], saved.values_at("status", "photo_count", "review_version")
    assert_equal old.first, review.current["photos"].first
    refute_equal old.last, review.current["photos"].last
    assert_equal [ "pending", "pending" ], review.current["checks"].values
    assert_equal 0, review.control["edits"]
    scan(1, "pass", "pass")
    photo_request(buyer_path, original, [ jpg, png ], status: :conflict)
    edit = draft("edit", count: 2, keep: [ 2 ], uploads: 0)
    assert_no_difference("ActiveStorage::Attachment.count") do
      result = photo_request(buyer_path, edit)
      assert_equal [ 1, 3, "待检测" ], result.values_at("photo_count", "review_version", "status")
      assert_equal result, photo_request(buyer_path, edit)
      photo_request(buyer_path, edit.merge(keep: [ 1 ]), status: :conflict)
      photo_request(buyer_path, edit.merge(keep: []), status: :conflict)
    end
    assert_equal 1, review.control["edits"]
    assert_empty Appointments::Reviews.public_entries(@taker.id)
    scan(1, "pass")
    photo_request(buyer_path, draft("late", count: 1), [ jpg ], status: :conflict)
    assert_equal 1, Review.count
    assert_equal 3, review.version
  end

  test "remove all current images explicitly and keep inaccessible historical evidence" do
    photo_request(buyer_path, draft, [ jpg ])
    scan(1, "pass")
    previous = review.current["photos"].sole.fetch("id")
    changed = draft("remove", count: 1, uploads: 0)
    result = photo_request(buyer_path, changed)
    assert_equal [ 0, "已公开" ], result.values_at("photo_count", "status")
    assert_equal result, photo_request(buyer_path, changed)
    assert_equal [ previous ], review.photos_attachments.ids
    assert_empty review.current["photos"]
    assert_raises(Patients::Denied) { Appointments::Reviews.public_photo(review.id, version: 1, attachment_id: previous) }
    assert_raises(Patients::Denied) { Appointments::Reviews.photo(@a, @row.id, direction: 1, version: 2, attachment_id: previous) }
  end

  test "only the active final worker gets internal correction hints, never the image, text or rating" do
    assert_equal 0, correction.fetch("photo_count")
    original = draft(direction: 2, uploads: 2).merge(content: "内部记录")
    saved = photo_request(staff_path, original, [ jpg, png ])
    assert_equal %w[attempt_no issues number photo_count review_version status version], saved.keys.sort
    assert_equal "待检测", saved["status"]
    correction(status: :conflict)
    scan(2, "pass", "reject", "pass")
    assert_equal [ "第 1 张图片" ], correction["issues"]
    assert_equal 2, correction["photo_count"]
    change = draft("correct", count: 2, keep: [ 2 ], uploads: 0, direction: 2)
    photo_request(staff_path, change.merge(keep: [ 1 ]), status: :conflict)
    assert_equal 1, photo_request(staff_path, change)["photo_count"]
    scan(2, "pass")
    correction(status: :conflict)
    assert_empty Appointments::Reviews.public_entries(@taker.id)
    assert_equal 0, review(2).control["edits"]
    assert_raises(Patients::Denied) do
      Appointments::Reviews.photo(@session, @row.id, direction: 2, version: 2, attachment_id: review(2).photos_attachments.first.id)
    end
  end

  test "one appeal for the received public version, with proof separate from the original pictures" do
    photo_request(buyer_path, draft, [ jpg ])
    scan(1, "pass")
    body = appeal(2)
    photo_request(appeal_path, body.merge(review_id: review.id + 1), [ jpg, png ], status: :not_found)
    photo_request(appeal_path, body.merge(review_version: 2), [ jpg, png ], status: :conflict)
    score = Review.scores([ @taker.id ])
    saved = photo_request(appeal_path, body, [ jpg, png ])
    assert_equal %w[attempt_no no number photo_count review_id review_version status version], saved.keys.sort
    assert_equal [ 2, "pending", 1 ], saved.values_at("photo_count", "status", "review_version")
    assert_equal score, Review.scores([ @taker.id ])
    assert_equal 2, review.appeal_photos_attachments.count
    assert_equal 1, review.photos_attachments.count
    assert_no_difference([ "Log.count", "ActiveStorage::Blob.count" ]) do
      assert_equal saved, photo_request(appeal_path, body, [ jpg, png ])
      photo_request(appeal_path, body, [ png, jpg ], status: :conflict)
      photo_request(appeal_path, body.merge(reason: "其他说明"), [ jpg, png ], status: :conflict)
    end
    proof_id = review.appeal["attachment_ids"].first
    assert_raises(Patients::Denied) { Appointments::Reviews.public_photo(review.id, version: 1, attachment_id: proof_id) }
    assert_equal 1, Log.where(action: "appointment.review_appealed").count
    assert_equal "image/jpeg", Appointments::ReviewAppeal.photo(@session, @row.id, no: saved["no"], attachment_id: proof_id).first
  end

  test "old appointment, changed worker, different account, stale role and withdrawn status cannot attach" do
    data = draft
    staff = draft(direction: 2)
    assert_no_difference([ "ActiveStorage::Blob.count", "Review.count" ]) do
      photo_request(buyer_path, data, [ jpg ], headers: {}, status: :unauthorized)
      photo_request(buyer_path, data, [ jpg ], app: @channel, status: :unauthorized)
      photo_request(buyer_path, data, [ jpg ], headers: buyer_headers(@other), status: :not_found)
      photo_request(buyer_path.sub(@row.order_no, "000000000001"), data, [ jpg ], status: :not_found)
      photo_request(staff_path, staff.merge(attempt_no: "000000000001"), [ jpg ], status: :not_found)
      photo_request(staff_path, staff, [ jpg ], headers: @staff_headers.except("X-Role-Version"), status: :conflict)
      correction(query: "attempt_no=#{attempt}&attempt_no=#{attempt}", status: :bad_request)
      correction(query: "attempt_no=000000000001", status: :not_found)
      @row.touch
      photo_request(buyer_path, data, [ jpg ], status: :conflict)
      photo_request(staff_path, staff, [ jpg ], status: :conflict)
      @taker.update!(status: 3)
      photo_request(staff_path, draft(direction: 2), [ jpg ], status: :conflict)
      correction(status: :conflict)
    end
  end

  test "an invalid image does not disclose another order, a wrong round or an unrelated appeal" do
    bad = -> { Rack::Test::UploadedFile.new(jpg.path, "image/png", true, original_filename: "wrong.png") }
    data = draft(direction: 2)
    Taker.create!(area: @area, user: @other, status: 1, name: "样本服务员", nickname: "样本", phone: "00000000")
    binding = UserApp.create!(app: @channel, user: @other, openid: SecureRandom.hex)
    headers = { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding).fetch(:token)}" }
    get route("session/role"), headers: headers
    assert_response :ok
    post route("session/role/staff"), headers: headers, params: response.parsed_body.slice("role_version"), as: :json
    assert_response :ok
    headers["X-Role-Version"] = response.parsed_body.fetch("role_version")
    photo_request(staff_path, data, [ bad.call ], headers: headers, status: :not_found)
    photo_request(staff_path, data.merge(attempt_no: "000000000001"), [ bad.call ], status: :not_found)
    photo_request(buyer_path, draft, [ bad.call ], headers: buyer_headers(@other), status: :not_found)
    photo_request(staff_path, data, [ bad.call ], status: :unprocessable_content)
    Appointments::Reviews.submit!(@a, @row.id, direction: 1, version: 0, key: "star", rating: 4)
    photo_request(appeal_path, appeal, [ bad.call ], headers: headers, status: :not_found)
    photo_request(appeal_path, appeal.merge(review_id: review.id + 1), [ bad.call ], status: :not_found)
    assert_nil review.appeal
    assert_not Review.exists?(order_id: @row.id, direction: 2)
  end

  test "old keys, unavailable metadata, hidden images and a claim on an older version are never silently replaced" do
    data = draft
    photo_request(buyer_path, data, [ png ])
    scan(1, "pass")
    blob = review.photos_attachments.sole.blob
    blob.update!(metadata: blob.metadata.except(Appointments::ReviewPhotoSubmission::RECEIPT))
    photo_request(buyer_path, data, [ png ], status: :conflict)
    original = appeal
    receipt = photo_request(appeal_path, original, [ jpg ])
    photo_request(buyer_path, draft("updated", count: 1, keep: [ 1 ]), [ jpg ])
    scan(1, "pass", "pass")
    photo_request(appeal_path, appeal, [ jpg ], status: :conflict)
    assert_equal receipt.fetch("no"), photo_request(appeal_path, original, [ jpg ])["no"]
    assert_equal 1, review.appeal["version"]
    assert_equal 2, review.version
    photo_request(buyer_path, draft("initial", count: 2), [ png ], status: :conflict)
    Appointments::Reviews.moderate!(@desk, @row.id, review_id: review.id, version: review.version, order_version: version,
      step: "hide", checked: "1", reason: "模拟隐私核实")
    assert_empty Appointments::Reviews.public_entries(@taker.id)
    assert_raises(Patients::Denied) do
      Appointments::Reviews.public_photo(review.id, version: review.version, attachment_id: review.current["photos"].first["id"])
    end
    assert_equal 1, Log.where(action: "appointment.review_appealed").count
    assert_equal 1, review.appeal_photos_attachments.count
  end

  test "the multipart form rejects unrelated fields, declared count mismatch and ambiguous keep instructions" do
    data = draft
    [ { upload_count: 2 }, { upload_count: "1" }, { rating: 4.0 }, { keep: nil }, { keep: [ 1 ] },
      { user_id: 1 }, { status: 1 }, { attachment_ids: [] }, { content: nil }, { photo_count: "1" },
      { direction: 2 }, { key: "wrong key" }, { review_version: -1 }, { version: 1.25 } ].each do |bad|
      photo_request(buyer_path, data.merge(bad), [ jpg ], status: :bad_request)
    end
    photo_request(buyer_path, data.except(:keep), [ jpg ], status: :bad_request)
    photo_request(buyer_path, data.merge(upload_count: 0), status: :bad_request)
    photo_request("#{buyer_path}?owner=test", data, [ jpg ], status: :bad_request)
    photo_request(buyer_path, data, [ jpg, png ], status: :bad_request)
    post route(buyer_path, @apps.first), headers: @buyer_headers, params: { payload: data.to_json, photos: [ jpg ], identity: 1 }
    assert_response :bad_request
    post route(buyer_path, @apps.first), headers: @buyer_headers, params: { payload: data.to_json.sub("{", '{"version":1,'), photos: [ jpg ] }
    assert_response :bad_request
    post route(buyer_path, @apps.first), headers: @buyer_headers, params: { payload: data.to_json, photo: jpg }
    assert_response :bad_request
    [ [ 1, 1 ], [ 2, 1 ], [ 0 ], [ "1" ], [ nil ] ].each do |positions|
      photo_request(buyer_path, data.merge(photo_count: 2, keep: positions), [ jpg ], status: :bad_request)
    end
    assert_empty Review.where(order_id: @row.id)
  end

  test "the encrypted files, review and audit roll back together on a failed write" do
    before = @row.reload.attributes
    failed = ->(log) { raise ActiveRecord::RecordNotSaved if log.action.in?(%w[appointment.review_added appointment.review_appealed]) }
    begin
      Log.set_callback(:create, :before, failed)
      assert_no_difference([ "Review.count", "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ]) do
        photo_request(buyer_path, draft(uploads: 2), [ jpg, png ], status: :conflict)
      end
      assert_equal before, @row.reload.attributes
    ensure
      Log.skip_callback(:create, :before, failed)
    end
    Appointments::Reviews.submit!(@a, @row.id, direction: 1, version: 0, key: "star", rating: 4)
    original = @row.reload.attributes
    begin
      Log.set_callback(:create, :before, failed)
      assert_no_difference([ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ]) do
        photo_request(appeal_path, appeal, [ jpg ], status: :conflict)
      end
      assert_nil review.appeal
      assert_equal original, @row.reload.attributes
    ensure
      Log.skip_callback(:create, :before, failed)
    end
  end

  test "revocation while the proof is uploading aborts the final authorization and purges prepared files" do
    Appointments::Reviews.submit!(@a, @row.id, direction: 1, version: 0, key: "star", rating: 4)
    person = @taker
    revoke = ->(blob) { person.update!(status: 3) if blob.filename.to_s == "proof.bin" }
    begin
      ActiveStorage::Blob.set_callback(:create, :after, revoke)
      assert_no_difference([ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ]) do
        photo_request(appeal_path, appeal, [ png ], status: :conflict)
      end
    ensure
      ActiveStorage::Blob.skip_callback(:create, :after, revoke)
    end
    assert_equal 3, @taker.reload.status
    assert_nil review.appeal
    assert_empty Log.where(action: "appointment.review_appealed")
  end

  test "a stale original during conversion or an unexpected receipt aborts the write" do
    order = @row
    move = ->(blob) { order.touch if blob.filename.to_s == "proof.bin" }
    previous = version
    begin
      ActiveStorage::Blob.set_callback(:create, :after, move)
      assert_no_difference([ "ActiveStorage::Blob.count", "Review.count" ]) do
        photo_request(buyer_path, draft, [ png ], status: :conflict)
      end
    ensure
      ActiveStorage::Blob.skip_callback(:create, :after, move)
    end
    assert_operator version, :>, previous
    handler = Appointments::Reviews
    original = handler.instance_method(:summary)
    begin
      handler.define_method(:summary) { original.bind_call(self).merge(photos: []) }
      assert_no_difference([ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count", "Review.count" ]) do
        photo_request(buyer_path, draft, [ jpg ], status: :conflict)
      end
    ensure
      handler.define_method(:summary, original)
    end
    assert_empty Log.where(action: "appointment.review_added")
  end

  test "WeChat temporary names retain format checking, oversized totals and invalid second files reject the whole request" do
    original = draft(uploads: 2)
    bad = Rack::Test::UploadedFile.new(jpg.path, "image/png", true, original_filename: "pretend.png")
    photo_request(buyer_path, original, [ jpg, bad ], status: :unprocessable_content)
    huge = jpg
    huge.tempfile.truncate(10.megabytes)
    photo_request(buyer_path, original, [ jpg, huge ], status: :unprocessable_content)
    assert_empty Review.where(order_id: @row.id)
    temporary = Rack::Test::UploadedFile.new(png.path, "application/octet-stream", true, original_filename: "wx-tmp.tmp")
    assert_equal 1, photo_request(buyer_path, draft, [ temporary ])["photo_count"]
  end
end
