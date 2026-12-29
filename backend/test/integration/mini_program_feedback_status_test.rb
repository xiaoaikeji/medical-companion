require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/mini_program_review_photos"

class MiniProgramFeedbackStatusTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include MiniProgramReviewPhotos

  Flow = Appointments::Completion

  test "required feedback is a submission fact even on a self-labelled profile and never a medical grant" do
    @required = true
    prepare_review
    @patient.update!(relationship: "本人")
    start_service
    @service.update!(rules: @service.rules.merge("feedback_required" => false))
    assert_raises(Catalog::Error) { submit }
    submit(feedback: "私密反馈测试", photos: [ jpg ])
    assert_equal expected, read_status
    active = @row.reload.attributes
    assert_equal expected, read_status
    refute Appointments::FeedbackPhoto.authorized?(UserApp.for_app(@apps.first).find_by!(user: @buyer), @row)
    assert_raises(Patients::Denied) { Flow.feedback(@a, @row.id, version: version) }
    assert_raises(Patients::Denied) { Flow.feedback(@a, @row.id, version: version, photo: @row.feedback_photos_attachments.sole.id) }
    assert_equal active, @row.reload.attributes
    Flow.confirm!(@a, @row.id, version: version)
    assert_equal expected, read_status
    assert_empty Log.where(action: "appointment.feedback_read")
  end

  test "optional feedback is skippable, including confirmed orders with later rule changes" do
    prepare_review
    start_service
    @service.update!(rules: @service.rules.merge("feedback_required" => true))
    submit
    assert_equal expected(false), read_status
    Flow.confirm!(@a, @row.id, version: version)
    assert_equal expected(false), read_status
  end

  test "photo-only submission never opens a blob and broken or duplicate links require review" do
    prepare_review
    start_service
    submit(photos: [ jpg, png ])
    assert_equal expected, read_status
    original = @row.reload.details
    ids = @row.fulfillment.fetch("feedback_photo_ids")
    [ [], [ ids.last ], ids.reverse + ids, [ ids.last, ids.last + 100 ], [ ids.last.to_s ], false, nil ].each do |links|
      @row.update_column(:details, original.deep_merge("fulfillment" => { "feedback_photo_ids" => links }))
      assert_equal "feedback_mismatch", read_status(:conflict)["code"]
    end
  end

  test "only this order's buyer and active app session in user role can read its status" do
    prepare_review
    start_service
    submit(feedback: "私密反馈测试")
    read_status(:unauthorized, headers: {})
    read_status(:unauthorized, app: @channel)
    read_status(:not_found, headers: buyer_headers(@other))
    read_status(:conflict, app: @channel, headers: @staff_headers)
    read_status(:conflict, headers: @buyer_headers.merge("X-Role-Version" => "wrong"))
    read_status(:not_found, number: "bad")
    read_status(:not_found, number: "000000000001")
    get route("session/role", @apps.first), headers: @buyer_headers
    assert_response :ok
    role = response.parsed_body.fetch("role_version")
    assert_equal expected, read_status(headers: @buyer_headers.merge("X-Role-Version" => role))
    other_login = UserApp.for_app(@channel).find_by!(user: @buyer)
    assert_equal expected, read_status(app: @channel, headers: { "Authorization" => "Bearer #{MiniProgramSession.issue!(other_login).fetch(:token)}" })
    @buyer.update!(status: "disabled")
    read_status(:forbidden)
  end

  test "incomplete and interrupted records cannot be treated as normal submissions" do
    prepare_review
    read_status(:not_found)
    start_service
    read_status(:not_found)
    Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "测试中断")
    read_status(:not_found)
  end

  test "no extra request fields or inline booleans open feedback or advance a due completion" do
    prepare_review
    start_service
    submit(feedback: "私密反馈测试")
    @row.reload
    details = @row.details.deep_merge("fulfillment" => { "authorized" => true, "feedbackGrant" => true })
    @row.update_column(:details, details)
    travel_to Time.iso8601(@row.fulfillment.fetch("completion_due_at")) + 1.second
    read_status(:bad_request, suffix: "?authorized=true")
    read_status(:bad_request, suffix: "?patient_id=1")
    read_status(:bad_request, suffix: "?photo=1")
    process(:get, route(endpoint, @apps.first), headers: @buyer_headers.merge("RAW_POST_DATA" => "{}"))
    assert_response :bad_request
    assert_equal expected, read_status
    assert_equal "pending_completion", @row.reload.status
    assert_raises(Patients::Denied) { Flow.feedback(@a, @row.id, version: version) }
    @patient.update_column(:deleted_at, Time.current)
    read_status(:not_found)
  end

  test "wrong round and inconsistent evidence are not a skip or a grant" do
    @required = true
    prepare_review
    start_service
    submit(feedback: "私密反馈测试")
    original = @row.reload.details
    events = @row.fulfillment.fetch("completion_events")
    [ { "feedback_required" => false }, { "feedback_required" => 1 }, { "feedback" => " " },
      { "completion_events" => [] }, { "completion_events" => events + events },
      { "completion_events" => [ { "action" => "submitted", "actor" => "User", "actor_id" => @buyer.id } ] },
      { "completion_method" => "confirmed" }, { "ended_at" => "bad" } ].each do |change|
      @row.update_column(:details, original.deep_merge("fulfillment" => change))
      assert_equal "feedback_mismatch", read_status(:conflict)["code"]
    end
    @row.update_column(:details, original.merge("fulfillment" => original.fetch("fulfillment").except("feedback")))
    read_status(:conflict)
    @row.update_column(:details, original.deep_merge("fulfillment" => { "attempt_no" => "000000000005" }))
    read_status(:not_found)
  end

  private

  def arrival_setup
    super
    @service.update!(rules: @service.rules.merge("feedback_required" => true)) if @required
  end

  def start_service
    travel_to @at + 10.minutes
    confirmed(@row)
    verify(@row, read_code(@row))
    travel_to @at + 5.hours
  end

  def submit(**options)
    Flow.submit!(@session, @row.id, **current(@row.reload), **options)
  end

  def endpoint(number = @row.order_no) = "appointments/#{number}/feedback/status"

  def expected(submitted = true)
    { "number" => @row.order_no, "version" => version, "required" => !!@required,
      "status" => submitted ? "submitted" : "skipped", "access" => submitted ? "unverified" : "not_applicable" }
  end

  def read_status(status = :ok, app: @apps.first, headers: @buyer_headers, number: @row.order_no, suffix: "")
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      assert_no_queries_match(/SELECT\s+(?:"patients"\.\*|[^;]*"(?:id_number|insurance_number)")\s+FROM\s+"patients"|FROM "active_storage_blobs"/i) do
        get route(endpoint(number) + suffix, app), headers: headers
      end
    end
    assert_no_match(/私密反馈测试|feedback_photo_ids|feedback_required|authorized|feedbackGrant|attachment|actor_id|phone|photo_count/, response.body)
    checked_photos(status)
  end
end
