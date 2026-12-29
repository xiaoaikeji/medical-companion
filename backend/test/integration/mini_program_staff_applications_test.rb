require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramStaffApplicationsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @second = %w[松城 榕城].map do |name|
      App.create!(provider: "wechat", status: "active", nickname: name, appid: "wx#{SecureRandom.hex(8)}")
    end
    @owner = User.create!(platform: "wechat", nickname: "竹雨")
    @binding = identity(@owner, @program)
    @headers = auth(@binding)
    @route = "/api/apps/wechat/#{@program.appid}/staff/application"
    @main = area(1)
    @district = area(2, @main)
    @other = area(3)
    @settings = Setting.create!(key: "booking", settings: { taker_apply: false })
    @time = 3.days.ago.change(usec: 0)
    @row = Taker.create!(area: @main, user: @owner, name: "王小舟", phone: "13811112222", nickname: "代称",
      applied_at: @time, profile: { preferences: { excluded_service_ids: [ 23 ] }, area_ids: [ @district.id ] },
      audit: { agreement_version: "v3", agreed_at: @time.iso8601, blocked_service_ids: [ 26 ] }, note: "不可见的备注")
    @manual = skill("应急能力", true)
    @ordinary = skill("陪同引导", false)
    @expiry = 2.months.from_now.beginning_of_minute.utc.iso8601(3)
  end

  teardown do
    ActiveStorage::Blob.where(filename: "proof.bin").each { |blob| blob.service.delete(blob.key) }
  end

  test "neither an open flag nor unverified settings create a new application or claim a matching phone" do
    @row.update!(user: nil)
    @owner.verify_mobile!(@row.phone)
    assert_no_difference([ "Taker.count", "TakerSkill.count", "Log.count" ]) do
      assert_equal "closed", read["entry"]
      @settings.update!(settings: { taker_apply: "true" })
      assert_equal "closed", read["entry"]
      @settings.update!(settings: { taker_apply: true })
      Setting.create!(key: "operations", settings: { agreements: { signup: { version: "v3", attachment_id: 17 } } })
      assert_equal({ "status" => nil, "can_enter" => false, "can_apply" => false, "can_resubmit" => false,
        "entry" => "agreement_unavailable" }, read)
      change("resubmit", revision: "1" * 64, confirm: true)
      assert_response :conflict
      change("skill", revision: "1" * 64, skill_id: @ordinary.id)
      assert_response :conflict
      assert_nil @row.reload.user_id
    end
  end

  test "read-only for an offline profile, unavailable agreement, archive, suspension and passed review" do
    admission = @row.audit
    [ nil, false, "", 1, "2026-02-30T00:00:00Z", 1.day.from_now.iso8601 ].each do |bad|
      @row.update!(audit: admission.merge("agreed_at" => bad), status: 2)
      read_only
    end
    @row.update!(audit: admission.except("agreement_version"))
    read_only
    @row.update!(audit: admission, applied_at: nil)
    read_only
    [ 1, 4, 3 ].each do |status|
      @row.update!(status: status, applied_at: @time)
      assert_equal status != 3, read_only["can_enter"]
    end
    @row.update!(deleted_at: Time.current)
    assert_equal "archived", read_only["entry"]
    @row.update!(user: nil)
    assert_equal "closed", read_only["entry"]
  end

  test "the original application belongs to the account, the revision only to this login and actual item state" do
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) { read }
    other = User.create!(platform: "wechat")
    token = auth(identity(other, @program))
    fresh = read
    assert_equal 0, fresh["status"]
    refute fresh["can_resubmit"]
    assert_equal [ @district.id ], fresh["area_ids"]
    assert_nil read(headers: token)["status"]
    get @route.sub(@program.appid, @second.appid), headers: @headers
    assert_response :unauthorized
    second = auth(identity(@owner, @second))
    alt = read(route: @route.sub(@program.appid, @second.appid), headers: second)
    assert_equal fresh.except("revision"), alt.except("revision")
    refute_equal fresh["revision"], alt["revision"]
    [ token, auth(@binding), @headers.merge("X-Role-Version" => "a" * 64) ].each do |headers|
      post @route + "/skill", headers: headers, as: :json, params: { revision: fresh["revision"], skill_id: @ordinary.id }
      assert_response :conflict
    end
    @ordinary.update!(rules: @ordinary.rules.merge("review_required" => true))
    change("skill", revision: fresh["revision"], skill_id: @ordinary.id)
    assert_response :conflict
    @binding.update!(status: "disabled")
    get @route, headers: @headers
    assert_response :forbidden
    assert_empty @row.taker_skills
  end

  test "a real operator can reject and admit the same application, only the applicant may resubmit it" do
    submit = read.fetch("revision")
    change("skill", revision: submit, skill_id: @ordinary.id)
    assert_response :ok
    assert_equal 0, response.parsed_body["status"]
    item = @row.taker_skills.sole
    assert item.effective_at?(Time.current)
    assert_equal false, item.details.fetch("reviewed")
    refute item.history.first.key?("actor_id")
    assert_equal 1, user_logs("submit").count
    change("skill", revision: submit, skill_id: @ordinary.id)
    assert_response :conflict
    assert_equal 1, @row.taker_skills.sole.history.size
    decide("decline")
    note = read
    assert_equal "请更正服务范围", note.fetch("reason")
    assert note["can_resubmit"]
    state = @row.reload.attributes.slice("user_id", "applied_at", "nickname", "note")
    audit = @row.audit.except("reason")
    old = review_token("reapply")
    [ { confirm: false }, { area_id: @main.id }, { area_ids: [] }, { area_id: @other.id, area_ids: [ @district.id ] },
      { name: "" }, { phone: "invalid" } ].each do |fields|
      change("resubmit", { revision: note["revision"], confirm: true }.merge(fields))
      assert_response :unprocessable_content
      assert_equal 2, @row.reload.status
    end
    corrected = { revision: note["revision"], confirm: true, area_id: @other.id, area_ids: [], name: "汪小舟", phone: "13811113333" }
    assert_no_difference("Taker.count") { change("resubmit", corrected) }
    assert_response :ok
    assert_equal 0, response.parsed_body["status"]
    assert_equal response.parsed_body, read
    assert_equal [ "汪小舟", "13811113333", @other.id, [] ], [ @row.reload.name, @row.phone, @row.area_id, @row.area_ids ]
    assert_equal [ 23 ], @row.profile.dig("preferences", "excluded_service_ids")
    assert_equal state, @row.attributes.slice(*state.keys)
    assert_equal audit, @row.audit
    assert_equal [ 2, 0 ], user_logs("reapply").sole.details.values_at("before_status", "after_status")
    refute_match(/汪小舟|13811113333/, user_logs("reapply").sole.details.to_json)
    assert_raises(TakerChange::Conflict) { TakerDecision.new(operator, @row).apply!(decision: "reapply", token: old) }
    change("resubmit", corrected)
    assert_response :conflict
    decide("admit")
    assert_equal [ 4, true, false ], read.values_at("status", "can_enter", "can_resubmit")
  end

  test "a real single image is encrypted, reviewed by an operator, replaced after rejection and never returned" do
    decide("decline")
    form = { revision: read.fetch("revision"), skill_id: @manual.id, expires_at: @expiry }
    change("skill", form)
    assert_response :unprocessable_content
    [ nil, false, @time.utc.iso8601(3), "2027-02-29T00:00:00.000Z", "2030-03-01" ].each do |expiry|
      upload(form.merge(expires_at: expiry))
      assert_response :unprocessable_content
    end
    upload(form, file: fixture_file_upload("storage.png", "image/jpeg"))
    assert_response :unprocessable_content
    assert_empty @row.taker_skills
    temporary = Rack::Test::UploadedFile.new(photo.path, "application/octet-stream", true, original_filename: "wx-tmp.tmp")
    assert_difference("ActiveStorage::Blob.count", 1) { upload(form, file: temporary) }
    assert_response :ok
    assert_equal "[FILTERED]", request.filtered_parameters["payload"]
    assert_equal 2, response.parsed_body["status"]
    assert_equal 0, manual_result["status"]
    item = @row.taker_skills.sole
    assert_equal [ 0, false ], [ item.status, item.details["reviewed"] ]
    attachment = item.proofs_attachments.sole
    assert_equal "proof.bin", attachment.blob.filename.to_s
    assert_equal "application/octet-stream", attachment.blob.content_type
    refute_equal photo.tempfile.read, attachment.blob.download
    assert_equal "image/jpeg", TakerProof.read(item, attachment.id).first
    assert_no_difference("ActiveStorage::Blob.count") { upload(form) }
    assert_response :conflict
    review(item, "reject")
    assert_equal "请更换清晰证明", manual_result["reason"]
    form[:revision] = read.fetch("revision")
    upload(form)
    assert_response :ok
    assert_equal 2, response.parsed_body["status"]
    assert_equal 0, manual_result["status"]
    assert_equal [ 0, 2, 0 ], item.reload.history.map { |event| event["status"] }
    assert_equal 2, item.proofs_attachments.count
    refute_includes item.proof_ids, attachment.id
    assert_equal 1, user_logs("resubmit").count
    review(item, "approve")
    assert_equal 1, manual_result["status"]
    assert manual_result["effective"]
    assert_equal 2, @row.reload.status
    assert item.reload.effective_at?(Time.current)
  end

  test "new pending proof never extends or replaces a valid certificate before a real review" do
    form = { revision: read.fetch("revision"), skill_id: @manual.id, expires_at: @expiry }
    upload(form)
    assert_response :ok
    item = @row.taker_skills.sole
    review(item, "approve")
    original = item.reload.proof_ids
    upload(form.merge(revision: read.fetch("revision"), expires_at: 6.months.from_now.beginning_of_minute.utc.iso8601(3)))
    assert_response :ok
    assert_equal [ 1, "pending", false ], manual_result.values_at("status", "renewal", "can_submit")
    assert_equal original, item.reload.proof_ids
    assert_equal @expiry, item.expires_at.utc.iso8601(3)
    assert item.effective_at?(Time.current)
    refute item.effective_at?(3.months.from_now)
    item.update!(expires_at: 1.minute.ago)
    refute manual_result["effective"]
  end

  test "incomplete requirements never become an exemption and an exemption still needs all materials" do
    @manual.update!(rules: @manual.rules.except("review_required"))
    refute_includes read.fetch("skills").pluck("id"), @manual.id
    change("skill", revision: read.fetch("revision"), skill_id: @manual.id)
    assert_response :conflict
    @manual.update!(rules: @manual.rules.merge("review_required" => false))
    body = { revision: read.fetch("revision"), skill_id: @manual.id }
    upload(body)
    assert_response :unprocessable_content
    change("skill", body.merge(expires_at: @expiry))
    assert_response :unprocessable_content
    upload(body.merge(expires_at: @expiry))
    assert_response :ok
    assert_equal 1, manual_result["status"]
    assert_equal false, @row.taker_skills.sole.details.fetch("reviewed")
    assert_equal 0, @row.reload.status
  end

  test "revoked login, catalog change and audit failure leave no submitted item or unlinked image" do
    binding, cert = @binding, @manual
    on_blob = ->(_blob) { cert.update!(enabled: false) }
    with_callback(ActiveStorage::Blob, :create, :after, on_blob) do
      assert_no_difference("ActiveStorage::Blob.count") { upload(revision: read.fetch("revision"), skill_id: cert.id, expires_at: @expiry) }
      assert_response :conflict
    end
    cert.update!(enabled: true)
    failure = ->(log) { raise ActiveRecord::RecordInvalid.new(log) if log.action == "taker.submit" }
    with_callback(Log, :create, :before, failure) do
      assert_no_difference("ActiveStorage::Blob.count") { upload(revision: read.fetch("revision"), skill_id: cert.id, expires_at: @expiry) }
      assert_response :unprocessable_content
    end
    revoked = ->(_blob) { binding.update!(status: "disabled") }
    with_callback(ActiveStorage::Blob, :create, :after, revoked) do
      assert_no_difference("ActiveStorage::Blob.count") { upload(revision: read.fetch("revision"), skill_id: cert.id, expires_at: @expiry) }
      assert_response :forbidden
    end
    assert_empty @row.taker_skills
    assert_empty user_logs("submit")
  end

  test "private information, authority, malformed bodies and archived versions cannot cross the endpoint" do
    get @route + "?user_id=1", headers: @headers
    assert_response :bad_request
    get @route, headers: @headers, env: { "RAW_POST_DATA" => '{"taker_id":2}' }
    assert_response :bad_request
    @row.update!(status: 2, audit: @row.audit.merge("reason" => "接洽 13811112222 https://example.org/private"))
    refute read["reason"]
    revision = read.fetch("revision")
    %w[status reviewer_id approved_service_ids verified agreement_version user_id taker_id audit role].each do |key|
      change("resubmit", "revision" => revision, "confirm" => true, key => 1)
      assert_response :unprocessable_content
    end
    [ { attachment_id: 12 }, { status: 1 }, { verified: true }, { effective: true }, { manual: false } ].each do |extra|
      change("skill", { revision: revision, skill_id: @ordinary.id }.merge(extra))
      assert_response :unprocessable_content
    end
    upload({ revision: revision, skill_id: @manual.id, expires_at: @expiry }, file: [ photo, photo ])
    assert_response :bad_request
    post @route + "/skill", headers: @headers, params: { payload: '{"skill_id":1,"skill_id":2}', photo: photo }
    assert_response :bad_request
    @row.update!(deleted_at: Time.current)
    change("resubmit", revision: revision, confirm: true)
    assert_response :conflict
    assert_empty @row.taker_skills
  end

  test "malformed historical area and renewal objects never become user-facing data" do
    profile = @row.profile
    @row.update_column(:profile, profile.merge("area_ids" => [ { phone: "13811112222" } ]))
    get @route, headers: @headers
    assert_response :conflict
    assert_private
    @row.update_column(:profile, profile)
    @row.taker_skills.create!(skill: @manual, details: { renewal: { status: { attachment: "private" } } })
    get @route, headers: @headers
    assert_response :conflict
    assert_private
  end

  private

  def area(id, parent = nil)
    Area.create!(src: "local", src_id: id, name: "区域#{id}", fullname: "区域#{id}", enabled: true, parent: parent)
  end

  def skill(name, manual)
    Skill.create!(name: name, kind: manual ? 2 : 1, enabled: true, rules: Skill::CHECKS.keys.index_with { manual })
  end

  def identity(user, app)
    UserApp.create!(user: user, app: app, openid: SecureRandom.hex)
  end

  def auth(binding)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding).fetch(:token)}" }
  end

  def read(route: @route, headers: @headers)
    get route, headers: headers
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_private
    response.parsed_body
  end

  def read_only
    read.tap do |body|
      refute body["can_resubmit"]
      refute body.key?("revision")
      refute body.key?("skills")
      change("resubmit", revision: "2" * 64, confirm: true)
      assert_response :conflict
    end
  end

  def change(action, body)
    post "#{@route}/#{action}", headers: @headers, params: body, as: :json
    assert_private
  end

  def photo = fixture_file_upload("cover.jpg", "image/jpeg")

  def upload(body = nil, file: photo, **fields)
    post @route + "/skill", headers: @headers, params: { payload: (body || fields).to_json, photo: file }
    assert_private
  end

  def assert_private
    refute_match(/王小舟|汪小舟|代称|不可见的备注|1381111|blocked_service_ids|evidence|attachment|photo|file|user_id|taker_id|reviewer|actor_id|agreement_version|phone|applied_by|https?:/i, response.body)
  end

  def user_logs(action)
    Log.where(source: "user", actor_type: "User", actor_id: @owner.id, category: "personnel", target_type: "Taker", target_id: @row.id, action: "taker.#{action}")
  end

  def manual_result
    read.fetch("skills").find { |item| item["id"] == @manual.id }
  end

  def operator
    @operator ||= create_authorized_admin!(username: "apply_operator", role: "operator")
  end

  def review_token(action)
    evidence = TakerReview.new(@row.reload, Admins::UserAccess.new(operator))
    TakerDecision.new(operator, @row).token(action, evidence)
  end

  def decide(action)
    TakerDecision.new(operator, @row).apply!(decision: action, verified: "1", token: review_token(action), reason: "请更正服务范围")
  end

  def review(item, action)
    change = TakerQualification.new(operator, @row.reload, item.reload)
    change.review!(token: change.token, decision: action, verified: "1", reason: "请更换清晰证明")
  end

  def with_callback(type, event, timing, callback)
    type.set_callback(event, timing, callback)
    yield
  ensure
    type.skip_callback(event, timing, callback)
  end
end
