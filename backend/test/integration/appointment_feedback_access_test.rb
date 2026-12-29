require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/mini_program_review_photos"

class AppointmentFeedbackAccessTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include MiniProgramReviewPhotos

  Flow = Appointments::Completion
  Photo = Appointments::FeedbackPhoto
  TEXT = "内部反馈测试"

  setup { prepare_review }

  test "a genuine materials decision, family relationship and owner label are never medical feedback permission" do
    @service.update!(rules: @service.rules.merge("required_documents" => [ 1 ]))
    @at += 1.day
    @row = booked(at: @at, key: "documents")
    Appointments::Materials.confirm!(@desk, @row.id, version: version, required: [ 1 ], to_view: [ 1 ])
    owner = Patients::OrderAccess.new(@a)
    owner.decide!(@row.id, type: 1, allow: true, ticket: owner.review(@row.id)[:ticket])
    assert_equal [ 1 ], owner.review(@row.id)[:authorized]
    submit
    assert_empty @row.reload.details.dig("materials", "authorized_documents")
    @row.update_column(:details, @row.details.deep_merge("fulfillment" => { "authorized" => true, "feedbackGrant" => true }))
    [ "母亲", "本人" ].each do |relationship|
      @patient.update!(relationship: relationship)
      assert_no_queries_match(/FROM "active_storage_blobs"/i) do
        denied
        denied(photo: @photo.id)
        denied(@b)
        denied(@c)
      end
    end
    assert_empty reads
  end

  test "there is no public raw attachment, decryptor or message reader bypass" do
    submit
    assert_raises(Patients::Denied) { Photo.read(@row.reload, @photo.id) }
    assert_raises(Patients::Denied) { Photo.read(@row, @buyer) }
    %i[cipher unpack read_image read_text].each { |operation| refute_respond_to Photo, operation }
    denied(@session)
    denied(@buyer)
    denied(photo: false)
    denied(photo: @photo.id.to_s)
    denied(photo: @photo.id + 999)
    assert_raises(Patients::Denied) { Flow.feedback(@a, @row.id, version: version.to_f) }
    assert_raises(Catalog::Error) { Flow.feedback(@a, @row.id, version: version - 1) }
    assert_empty reads
  end

  test "the existing authorization boundary is checked exactly once per read, including after withdrawal" do
    submit
    decisions(true, true, false, false) do
      assert_equal TEXT, read_feedback[:feedback]
      assert_equal "image/jpeg", read_feedback(@b, photo: @photo.id).first
      denied
      denied(photo: @photo.id)
    end
    assert_equal 2, reads.count
    reads.each do |log|
      assert_equal [ @buyer.id, @row.id, "success" ], log.values_at(:actor_id, :target_id, :status)
      assert_equal({ "order_no" => @row.order_no }, log.details)
    end
    denied
  end

  test "wrong rounds, contradictory evidence, inactive profiles and non-boolean decisions never release a result" do
    submit
    decisions(1, "true", nil) { 3.times { denied } }
    original = @row.reload.details
    decisions do
      [ { "attempt_no" => "000000000002" }, { "scope" => [] }, { "feedback_required" => true },
        { "completion_events" => [] }, { "feedback_photo_ids" => [] }, { "completion_submitted_at" => "invalid" },
        { "termination" => { "result" => "partial" } } ].each do |change|
        @row.update_column(:details, original.deep_merge("fulfillment" => change))
        denied
        denied(photo: @photo.id)
      end
      @row.update_column(:details, original)
      @patient.update_column(:deleted_at, Time.current)
      denied
      @patient.update_column(:deleted_at, nil)
      @buyer.update!(status: "disabled")
      denied
    end
    assert_empty reads
  end

  test "failed audit, broken media and mismatched text purpose cannot return successful evidence" do
    submit
    original = @row.reload.details
    reject_log = ->(log) { raise ActiveRecord::RecordNotSaved if log.action == "appointment.feedback_read" }
    decisions(true, true, true, true, true) do
      begin
        Log.set_callback(:create, :after, reject_log)
        denied
        denied(photo: @photo.id)
      ensure
        Log.skip_callback(:create, :after, reject_log)
      end
      unrelated = @row.dup
      unrelated.id = @row.id + 100
      [ "malformed", Photo.seal_text(unrelated, TEXT) ].each do |encrypted|
        @row.update_column(:details, original.deep_merge("fulfillment" => { "feedback" => encrypted }))
        denied
      end
      @row.update_column(:details, original)
      @photo.blob.update_column(:key, SecureRandom.hex(24))
      denied(photo: @photo.id)
    end
    assert_empty reads
  end

  test "an optional skip has no content to authorize or audit" do
    submit(text: nil, photos: [])
    Flow.confirm!(@a, @row.id, version: version)
    decisions { denied }
    assert_empty reads
  end

  test "confirmed image-only submissions still require a fresh decision for each read" do
    submit(text: nil)
    Flow.confirm!(@a, @row.id, version: version)
    decisions(true, true, false) do
      assert_equal({ feedback: nil, photos: [ @photo.id ] }, read_feedback)
      assert_equal "image/jpeg", read_feedback(photo: @photo.id).first
      denied(photo: @photo.id)
    end
    assert_equal 2, reads.count
  end

  test "the prior text and image formats remain readable only behind the authorization decision" do
    submit
    key = Rails.application.key_generator.generate_key("appointment feedback v1", 32)
    legacy = ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    @row.reload
    scope = "feedback/#{@row.id}/#{@patient.id}/#{@row.fulfillment.fetch('attempt_no')}/#{@row.details.fetch('arrangement_revision', 0)}"
    assert_equal TEXT, legacy.decrypt_and_verify(@row.fulfillment.fetch("feedback"), purpose: "#{scope}/text")
    data = legacy.decrypt_and_verify(@photo.blob.download, purpose: scope)
    assert_equal "image/jpeg", data.first
    encrypted = legacy.encrypt_and_sign("旧格式测试", purpose: "#{scope}/text")
    @row.update_column(:details, @row.details.deep_merge("fulfillment" => { "feedback" => encrypted }))
    decisions(true, true) do
      assert_equal "旧格式测试", read_feedback[:feedback]
      assert_equal Base64.strict_decode64(data.last), read_feedback(photo: @photo.id).last
    end
    denied
    assert_equal 2, reads.count
  end

  private

  def submit(text: TEXT, photos: [ jpg ])
    travel_to @at + 10.minutes
    confirmed(@row.reload)
    verify(@row, read_code(@row))
    travel_to @at + 5.hours
    Flow.submit!(@session, @row.id, **current(@row.reload), feedback: text, photos: photos)
    @photo = @row.feedback_photos_attachments.sole if photos.any?
  end

  def read_feedback(session = @a, photo: nil) = Flow.feedback(session, @row.id, version: version, photo: photo)
  def reads = Log.where(action: "appointment.feedback_read", target_id: @row.id)

  def denied(session = @a, photo: nil)
    assert_raises(Patients::Denied) { read_feedback(session, photo: photo) }
  end

  # Exercise the existing domain boundary in isolation. This never creates
  # a grant, a production provider or a route for reading medical data.
  def decisions(*results)
    original = Photo.method(:authorized?)
    Photo.define_singleton_method(:authorized?) do |_, _|
      raise "unexpected verification" if results.empty?
      results.shift
    end
    yield
    assert_empty results
  ensure
    Photo.define_singleton_method(:authorized?, original)
  end
end
