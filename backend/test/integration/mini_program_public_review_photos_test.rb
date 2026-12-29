require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/mini_program_review_photos"

class MiniProgramPublicReviewPhotosTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include MiniProgramReviewPhotos

  setup do
    prepare_review
    complete_review_order
    @reader = buyer_headers(@other)
    photo_request(buyer_path, draft(uploads: 2).merge(content: "测试公开意见"), [ jpg, png ])
  end

  test "only the current approved review offers single image reads to another active customer" do
    assert_empty entries
    read(:not_found)
    approve
    original = @row.reload.attributes
    item = entries.sole
    assert_equal %w[content id name photo_count rating version], item.keys.sort
    assert_equal [ "测试公开意见", 2, 1 ], item.values_at("content", "photo_count", "version")
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      first = read
      assert_equal first, read
      assert_equal %w[area_id base64 content_type id photo_count position review_id version], first.keys.sort
      assert_equal [ @area.id, @taker.id, 2, 1, review.id, 1, "image/jpeg" ],
        first.values_at("area_id", "id", "photo_count", "position", "review_id", "version", "content_type")
      second = read(body: input(position: 2))
      assert_equal "image/png", second["content_type"]
      assert_equal Appointments::Reviews.public_photo(review.id, version: 1, attachment_id: review.current["photos"].last["id"]),
        [ second["content_type"], Base64.strict_decode64(second.fetch("base64")) ]
    end
    assert_equal original, @row.reload.attributes
  end

  test "an edit drops every old position until the retained picture passes in the new edition" do
    approve
    original = read(body: input(position: 2))
    photo_request(buyer_path, draft("edit", count: 2, keep: [ 2 ], uploads: 0))
    assert_empty entries
    read(:not_found)
    read(:not_found, body: input(version: 2))
    scan(1, "pass")
    read(:not_found)
    read(:not_found, body: input(version: 2, position: 2))
    assert_equal 1, entries.sole["photo_count"]
    assert_equal original["base64"], read(body: input(version: 2))["base64"]
  end

  test "hiding removes all images immediately and only the original decision flow can restore them" do
    approve
    moderate("hide")
    assert_empty entries
    read(:not_found)
    moderate("restore")
    assert_equal 2, entries.sole["photo_count"]
    assert_equal "image/jpeg", read["content_type"]
  end

  test "one rejection, internal feedback and appeal evidence never provide public positions" do
    scan(1, "pass", "pass", "reject")
    assert_empty entries
    read(:not_found)
    photo_request(buyer_path, draft("fix", count: 2, uploads: 1), [ jpg ])
    scan(1, "pass")
    photo_request(staff_path, draft("reply", direction: 2), [ png ])
    scan(2, "pass")
    photo_request(appeal_path, appeal, [ png ])
    assert_equal 1, entries.sole["photo_count"]
    assert_equal "image/jpeg", read(body: input(version: 2))["content_type"]
    read(:not_found, address: endpoint(review_id: review(2).id))
    read(:not_found, body: input(version: 2, position: 2))
  end

  test "a malformed selector, wrong version or attachment identifier never resolves an image" do
    approve
    [ { position: 0 }, { position: "1" }, { area_id: [] }, { area_id: 1.0 }, { version: -1 },
      { version: 2**53 }, { attachment_id: 1 }, { order_id: @row.id }, { id: @taker.id }, { direction: 1 } ].each do |change|
      read(:bad_request, body: input(**change))
    end
    read(:bad_request, body: input.except(:version))
    read(:bad_request, address: endpoint + "?position=2")
    read(:bad_request, address: endpoint(id: "bad"))
    read(:bad_request, address: endpoint(review_id: "01"))
    read(:not_found, body: input(version: 2))
    read(:not_found, body: input(position: 3))
    read(:not_found, address: endpoint(id: @taker.id + 100))
    post route(endpoint, @apps.first), params: input.to_json.sub("{", '{"position":2,'), headers: @reader.merge("Content-Type" => "application/json")
    assert_response :bad_request
    post route(endpoint, @apps.first), params: input, headers: @reader
    assert_response :bad_request
    get route(endpoint, @apps.first), headers: @reader
    assert_response :not_found
  end

  test "application, role, account and area must still match when the public image is opened" do
    approve
    read(:unauthorized, headers: {})
    read(:unauthorized, app: @channel)
    read(:conflict, headers: @staff_headers, app: @channel)
    read(:conflict, headers: @reader.merge("X-Role-Version" => "wrong"))
    second_login = UserApp.for_app(@channel).find_by!(user: @buyer)
    second = { "Authorization" => "Bearer #{MiniProgramSession.issue!(second_login).fetch(:token)}" }
    refute entries(app: @channel, headers: second).sole.key?("photo_count")
    read(:not_found, app: @channel, headers: second)
    south = Area.create!(parent: @area, src: "map", src_id: 2, name: "南区", fullname: "南区", enabled: true)
    @taker.update!(profile: @taker.profile.merge("area_ids" => [ south.id ]))
    refute entries(area: south).sole.key?("photo_count")
    read(:not_found, body: input(area_id: south.id))
    read(:not_found)
    south.update!(enabled: false)
    read(:unprocessable_content, body: input(area_id: south.id))
    @other.update!(status: "disabled")
    read(:forbidden)
  end

  test "delisting, loss of approved status or transfer of a worker account removes access" do
    approve
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    read(:not_found)
    @service.update!(rules: @service.rules.except("sale_closed"))
    @taker.update!(status: 4)
    read(:not_found)
    @taker.update!(status: 1, user: @buyer)
    read(:not_found)
    @taker.update!(user: @worker)
    @worker.update!(status: "disabled")
    read(:not_found)
  end

  test "missing evidence, incomplete per-item checks, stale order facts and broken links fail closed" do
    approve
    original = @row.reload.details
    [
      ->(item) { item["receipts"].delete("text") },
      ->(item) { item["checks"]["text"] = "pending" },
      ->(item) { item["checks"].delete("photo:#{item['photos'].first['id']}") },
      ->(item) { item["photos"] << item["photos"].last },
      ->(item) { item["photos"].first["key"] = "not-a-key" }
    ].each do |corrupt|
      details = original.deep_dup
      corrupt.call(details.dig("review_controls", "1", "history").last)
      @row.update_column(:details, details)
      refute entries.sole.key?("photo_count")
      read(:not_found)
    end
    @row.update_column(:details, original.deep_merge("fulfillment" => { "attempt_no" => "000000000005" }))
    read(:not_found)
    @row.update_column(:details, original)
    photo = review.photos_attachments.find(review.current.fetch("photos").first.fetch("id"))
    photo.update_column(:name, "appeal_photos")
    refute entries.sole.key?("photo_count")
    read(:not_found)
  end

  test "the media limit, detected type and storage errors are checked before bytes can leave the server" do
    approve
    service = Appointments::Reviews
    original = service.method(:public_photo)
    begin
      [ nil, [ "image/png", "not an image" ], [ "image/png", "".b ], [ "text/plain", "not an image" ],
        [ "image/jpeg", "x".b * (10.megabytes + 1) ], [ "image/jpeg", "invalid", "unexpected" ] ].each do |value|
        service.define_singleton_method(:public_photo) { |*, **| value }
        read(:conflict)
      end
      service.define_singleton_method(:public_photo) { |*, **| raise ActiveStorage::FileNotFoundError }
      read(:conflict)
    ensure
      service.define_singleton_method(:public_photo, original)
    end
    assert_equal "image/jpeg", read["content_type"]
  end

  private

  def approve = scan(1, "pass", "pass", "pass")

  def moderate(step)
    Appointments::Reviews.moderate!(@desk, @row.id, review_id: review.id, order_version: version, version: 1,
      step: step, checked: "1", reason: "核实测试依据")
  end

  def entries(app: @apps.first, area: @area, headers: @reader)
    get route("people/#{@taker.id}", app), headers: headers, params: { area_id: area.id }
    checked_photos(:ok).dig("reviews", "items")
  end

  def input(**change) = { area_id: @area.id, version: 1, position: 1 }.merge(change)
  def endpoint(id: @taker.id, review_id: review.id) = "people/#{id}/reviews/#{review_id}/photos/read"

  def read(status = :ok, body: input, headers: @reader, app: @apps.first, address: endpoint)
    post route(address, app), headers: headers, params: body, as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_no_match(/测试公开意见|attachment|actor_id|worker_id|order_no|buyer_id|filename|checksum|proof.bin|storage.png|cover.jpg|receipts/, response.body)
    if status == :ok
      assert_includes response.headers["Cache-Control"], "private"
      assert_nil response.headers["ETag"]
      assert_nil response.headers["Location"]
    else
      assert_not_includes response.body, "base64"
    end
    response.parsed_body unless response.body.empty?
  end
end
