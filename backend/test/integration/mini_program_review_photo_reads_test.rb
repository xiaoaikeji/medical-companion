require "test_helper"
require_relative "../support/mini_program_review_photos"

class MiniProgramReviewPhotoReadsTest < ActionDispatch::IntegrationTest
  include MiniProgramReviewPhotos

  setup do
    prepare_review
    complete_review_order
    photo_request(buyer_path, draft(uploads: 2), [ jpg, png ])
  end

  test "one private image at a time, including pending pictures, each read audited without a reusable reference" do
    previous = @row.reload.attributes
    assert_difference("reads.count", 3) do
      first = read(input)
      assert_equal first, read(input)
      second = read(input(2))
      assert_equal %w[base64 content_type number position review_version version], second.keys.sort
      assert_equal [ @row.order_no, version, 1, 2, "image/png" ], second.values_at("number", "version", "review_version", "position", "content_type")
      assert_equal "image/jpeg", first["content_type"]
      expected = Appointments::Reviews.photo(@a, @row.id, direction: 1, version: 1, attachment_id: review.current["photos"].last["id"])
      assert_equal expected, [ second["content_type"], Base64.strict_decode64(second.fetch("base64")) ]
    end
    assert_equal previous, @row.reload.attributes
    assert_equal [ 1, 1, 2 ], reads.map { |log| log.details["position"] }
    reads.each do |log|
      assert_equal [ "user", "User", @buyer.id, "Order", @row.id ], log.values_at(:source, :actor_type, :actor_id, :target_type, :target_id)
      assert_equal %w[direction order_no position review_id version], log.details.keys.sort
    end
    assert_empty Appointments::Reviews.public_entries(@taker.id)
  end

  test "an edition change retires old positions, even if a file is retained at a new position" do
    original = input(2)
    picture = read(original)
    scan(1, "pass", "pass")
    read(original, :conflict)
    photo_request(buyer_path, draft("changed", count: 2, keep: [ 2 ], uploads: 0))
    read(original.merge(version: version), :conflict)
    read(input(2), :not_found)
    retained = read(input)
    assert_equal 2, retained["review_version"]
    assert_equal picture["base64"], retained["base64"]
    assert_equal 2, reads.count
  end

  test "a different user, staff role, application, order, invalid selector or inactive identity cannot read" do
    data = input
    read(data, :unauthorized, headers: {})
    read(data, :unauthorized, app: @channel)
    read(data, :not_found, headers: buyer_headers(@other))
    read(data, :conflict, headers: @staff_headers, app: @channel)
    read(data, :not_found, path: path.sub(@row.order_no, "000000000001"))
    read(data, :not_found, path: path.sub(@row.order_no, "bad"))
    read(input(3), :not_found)
    [ { position: 0 }, { position: 1.0 }, { position: "1" }, { version: -1 }, { version: 2**53 },
      { review_version: 0 }, { direction: 2 }, { attachment_id: 1 }, { user_id: @buyer.id }, { no: "a" } ].each do |change|
      read(data.merge(change), :bad_request)
    end
    read(data, :bad_request, path: "#{path}?position=1")
    read(data.except(:position), :bad_request)
    post route(path, @apps.first), params: data, headers: @buyer_headers
    assert_response :bad_request
    post route(path, @apps.first), params: data.to_json.sub("{", '{"position":2,'), headers: @buyer_headers.merge("Content-Type" => "application/json")
    assert_response :bad_request
    get route(path, @apps.first), headers: @buyer_headers
    assert_response :not_found
    @buyer.update!(status: "disabled")
    read(data, :forbidden)
    assert_empty reads
  end

  test "an internal picture or appeal proof is never selected through buyer positions" do
    scan(1, "pass", "pass")
    photo_request(staff_path, draft("reply", direction: 2), [ png ])
    photo_request(appeal_path, appeal, [ png ])
    assert_equal "image/jpeg", read(input)["content_type"]
    read(input(3), :not_found)
    photo_request(buyer_path, draft("remove", count: 2, uploads: 0))
    read(input, :not_found)
    assert_equal 1, reads.count
  end

  test "receipt audit failure, unavailable media or an invalid media type disclose nothing" do
    failure = ->(log) { raise ActiveRecord::RecordNotSaved if log.action == "appointment.review_photo" }
    begin
      Log.set_callback(:create, :before, failure)
      read(input, :conflict)
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    service = Appointments::Reviews
    original = service.method(:photo)
    begin
      service.define_singleton_method(:photo) { |*, **| [ "image/jpeg", "not an image" ] }
      read(input, :conflict)
      service.define_singleton_method(:photo) { |*, **| raise MediaUpload::Invalid }
      read(input, :conflict)
    ensure
      service.define_singleton_method(:photo, original)
    end
    assert_empty reads
  end

  test "malformed current evidence or tampered archive content cannot be projected" do
    row = review
    row.current["photos"].first["key"] = "a" * 64
    row.order.update_columns(details: row.order.details)
    read(input, :conflict)
    row.photos_attachments.order(:id).last.blob.service.delete(row.photos_attachments.order(:id).last.blob.key)
    read(input(2), :conflict)
    assert_empty reads
  end

  private

  def reads = Log.where(target_id: @row.id, action: "appointment.review_photo").order(:id)
  def input(position = 1) = { version: version, review_version: review.version, position: position }
  def path = "#{buyer_path}/read"

  def read(data, status = :ok, headers: @buyer_headers, app: @apps.first, path: self.path)
    post route(path, app), headers: headers, params: data, as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_nil response.headers["ETag"]
    if status == :ok
      assert_equal "nosniff", response.headers["X-Content-Type-Options"]
      refute_match(/attachment|signed_id|proof.bin|digest|review_id|worker_id|openid|user_id|credential/, response.body)
    else
      refute_match(/base64|proof.bin|image\//, response.body)
    end
    response.parsed_body unless response.body.empty?
  end
end
