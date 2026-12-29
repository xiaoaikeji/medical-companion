require "test_helper"
require_relative "../support/mini_program_staff_orders"

class MiniProgramStaffMaintenanceTest < ActionDispatch::IntegrationTest
  include MiniProgramStaffOrders

  DETAILS = "staff/maintenance"
  SUBMIT = "#{DETAILS}/skills"
  PROJECTS = "staff/projects"

  setup do
    travel_to Time.zone.local(2027, 1, 6, 8)
    prepare_staff
    @taker.update!(profile: @taker.profile.merge("title" => "陪诊员", "years" => 2, "intro" => "熟悉流程",
      "tags" => [ "耐心" ], "preferences" => { "other" => "保留原值" }),
      note: "内部记录", audit: { "agreement_version" => "内部协议", "reason" => "内部意见" })
    @operator = create_authorized_admin!(username: "skills_manager", role: "operator")
    @cert = Skill.create!(name: "应急培训", kind: 2, enabled: true, rules: Skill::CHECKS.keys.index_with { true })
    @item = @taker.taker_skills.create!(skill: @cert, status: 2, details: { history: [ { status: 2, reason: "请补清晰证明" } ] })
    @future = 1.month.from_now.utc.iso8601(3)
  end

  teardown do
    ActiveStorage::Blob.where(filename: "proof.bin").each { |blob| blob.service.delete(blob.key) }
  end

  test "role-protected public profile and own registered abilities only, with active or resting access" do
    @taker.update!(status: 4)
    new_skill = Skill.create!(name: "未登记项", kind: 1, enabled: true)
    other = Taker.create!(area: @area, user: @other, name: "样本丙", nickname: "小丙", phone: "13000000111", status: 1)
    other.taker_skills.create!(skill: new_skill)
    result = details
    assert_equal %w[profile revision skills], result.keys.sort
    assert_equal({ "nickname" => @taker.nickname, "title" => "陪诊员", "years" => 2, "intro" => "熟悉流程",
      "tags" => [ "耐心" ], "area" => { "id" => @area.id, "name" => @area.fullname }, "areas" => [] }, result["profile"])
    assert_equal [ @cert.id, 2, true, false, "请补清晰证明" ], result["skills"].sole.values_at("id", "status", "can_submit", "effective", "reason")
    assert_equal @cert.rules, result["skills"].sole["requirements"]
    upload(input.merge(skill_id: new_skill.id), :not_found)
    @item.update!(details: { history: [ { status: 2, reason: "请联系 13000000000" } ] })
    refute details["skills"].sole.key?("reason")
    @item.update!(status: 3)
    refute details["skills"].sole["can_submit"]
    upload(input, :conflict)
    assert_equal 2, TakerSkill.count
  end

  test "manual evidence is pending until a real review, renewal preserves the old expiry and the original reviewer" do
    first = input.merge(expires_at: 1.hour.from_now.utc.iso8601(3))
    pending = upload(first)
    assert_equal [ 0, false, false ], pending["skills"].sole.values_at("status", "effective", "can_submit")
    assert_equal pending, details
    assert_equal 1, @item.reload.proof_ids.size
    refute @item.proofs.first.download.start_with?("\xFF\xD8".b)
    assert_equal [ "User", @worker.id, "user" ], submissions.sole.attributes.values_at("actor_type", "actor_id", "source")
    assert_nil @item.history.last["actor_id"]
    assert_nil @item.history.last["reviewer_id"]
    assert_no_difference([ "Log.count", "ActiveStorage::Blob.count" ]) { upload(first, :conflict) }
    decide("approve")
    original = @item.reload.proof_ids
    before = @item.expires_at
    assert_equal true, details["skills"].sole["effective"]
    request = input
    renewal = upload(request)["skills"].sole
    assert_equal [ 1, true, "pending", false ], renewal.values_at("status", "effective", "renewal", "can_submit")
    assert_equal original, @item.reload.proof_ids
    assert_equal before, @item.expires_at
    assert_equal 1, @item.renewal_ids.size
    refute_equal original, @item.renewal_ids
    travel_to before
    refute details["skills"].sole["effective"]
    decide("reject")
    rejected = details["skills"].sole
    assert_equal [ 1, "rejected", false, true, "请重新提交" ], rejected.values_at("status", "renewal", "effective", "can_submit", "reason")
    assert_equal original, @item.reload.proof_ids
    upload(input)
    decide("approve")
    current = details["skills"].sole
    assert_equal [ 1, "approved", true, @future ], current.values_at("status", "renewal", "effective", "expires_at")
    assert_equal @operator.id, @item.reload.history.last["reviewer_id"]
    refute_equal original, @item.proof_ids
    assert_equal %w[taker.resubmit taker.renew taker.resubmit], submissions.pluck(:action)
    assert_equal 1, @taker.reload.status
    refute_match(/blob|proof\.bin|cover\.jpg|attachment_ids|请重新提交/, Log.where(category: "personnel").pluck(:details).to_json)
  end

  test "only explicitly configured automatic items become effective after requirements and confirmation" do
    @cert.update!(rules: @cert.rules.merge("review_required" => false))
    auto = input.merge(effective: true)
    post_json(SUBMIT, auto, :unprocessable_content)
    upload(auto.except(:effective), :unprocessable_content)
    upload(auto.except(:expires_at), :unprocessable_content)
    [ "2027-02-29T03:00:00.000Z", "2027-02-01T03:01:01.000Z", Time.current.iso8601(3), 1 ].each do |expiry|
      upload(auto.merge(expires_at: expiry), :unprocessable_content)
    end
    assert_empty submissions
    assert_equal 2, @item.reload.status
    assert_equal true, upload(auto)["skills"].sole["effective"]
    refute @item.reload.details["reviewed"]
    assert_equal "免审通过", @item.result
    @cert.update!(rules: {})
    assert_equal [ false, false ], details["skills"].sole.values_at("effective", "can_submit")
    upload(input, :conflict)
    @cert.update!(enabled: false)
    refute details["skills"].sole["enabled"]
    assert_equal 1, submissions.count
  end

  test "a configured proof-free skill uses JSON and never creates another item or bypasses an existing review" do
    original = @item.id
    @cert.update!(rules: Skill::CHECKS.keys.index_with { false })
    body = input.except(:expires_at).merge(effective: true)
    result = post_json(SUBMIT, body, :ok)
    assert_equal [ 1, true, false, nil ], result["skills"].sole.values_at("status", "effective", "can_submit", "expires_at")
    assert_equal result, details
    post_json(SUBMIT, body, :conflict)
    assert_equal [ original ], @taker.reload.taker_skills.pluck(:id)
    assert_empty @item.reload.proofs
    assert_nil @item.history.last["reviewer_id"]
    assert_equal false, @item.details["reviewed"]
    assert_equal 1, submissions.count
    @cert.update!(rules: @cert.rules.merge("review_required" => true))
    resubmit = input.except(:expires_at)
    post_json(SUBMIT, resubmit.merge(effective: true), :unprocessable_content)
    pending = post_json(SUBMIT, resubmit, :ok)
    assert_equal [ "pending", false ], pending["skills"].sole.values_at("renewal", "effective")
    post_json(SUBMIT, input.except(:expires_at), :conflict)
    decide("approve")
    assert details["skills"].sole["effective"]
  end

  test "project preference only changes the personal opt-out, never the platform grant or original assignment" do
    staff_booking
    accept_staff_order
    original = @row.reload.attributes
    @taker.update!(status: 4)
    snapshot = @taker.reload.audit
    first = project
    assert_equal [ true, false, true ], first.values_at("accepting", "blocked", "can_change")
    closed = set_preference(first, false)
    assert_equal closed, project
    refute closed["accepting"]
    assert_equal [ @service.id ], @taker.reload.profile.dig("preferences", "excluded_service_ids")
    assert_equal "保留原值", @taker.profile.dig("preferences", "other")
    eligibility = TakerEligibility.new(@taker, account: @worker, items: [])
    assert_equal [ "本人已关闭" ], eligibility.restrictions(@service, groups: [])
    assert_empty eligibility.restrictions(@service, groups: [], accepted: true)
    assert_equal @row.order_no, staff_request(assignment)["number"]
    assert_equal original, @row.reload.attributes
    set_preference(first, false, :conflict)
    set_preference(closed, false, :conflict)
    @taker.update!(audit: snapshot.merge("blocked_service_ids" => [ @service.id ]))
    blocked = project
    assert_equal [ false, true, false ], blocked.values_at("accepting", "blocked", "can_change")
    set_preference(blocked, true, :conflict)
    @taker.update!(audit: snapshot)
    refute project["accepting"]
    assert set_preference(project, true)["accepting"]
    set_preference(first, false, :conflict)
    assert_equal snapshot, @taker.reload.audit
    assert_equal 4, @taker.status
    assert_equal 2, Log.where(action: "taker.project_preference").count
  end

  test "a project needs current qualifications, platform approval and an active catalog" do
    prior = project
    @service.update!(rules: @service.rules.merge("manual_approval_required" => true))
    refute project["can_change"]
    set_preference(prior, false, :conflict)
    @taker.update!(audit: @taker.audit.merge("approved_service_ids" => [ @service.id ]))
    assert project["can_change"]
    @service.update!(enabled: false, rules: @service.rules.merge("no_skill_required" => false, "sale_closed" => true))
    assert_empty projects["items"]
    set_preference(prior, false, :not_found)
    @service.service_skills.create!(group_no: 1, skill: @cert)
    @service.update!(enabled: true)
    assert_equal [ "closed", false ], project.values_at("state", "can_change")
    set_preference(project, false, :conflict)
    upload(input)
    decide("approve")
    assert project["can_change"]
    previous = project
    @cert.update!(enabled: false)
    set_preference(previous, false, :conflict)
    assert_empty @taker.reload.profile.dig("preferences", "excluded_service_ids").to_a
  end

  test "pagination is stable, inactive services are not offered and unexpected query data is rejected" do
    22.times do |i|
      @service.dup.tap { |row| row.name = "测试项目#{i}"; row.code = nil; row.save! }
    end
    first = projects
    assert_equal 20, first["items"].size
    assert_equal first["items"].last["id"], first["next_before_id"]
    second = staff_request("#{PROJECTS}?before_id=#{first['next_before_id']}")
    assert_equal 3, second["items"].size
    assert_nil second["next_before_id"]
    assert_equal Service.order(id: :desc).pluck(:id), (first["items"] + second["items"]).pluck("id")
    [ "#{PROJECTS}?before_id=0", "#{PROJECTS}?before_id=1&before_id=2", "#{DETAILS}?user_id=1" ].each do |path|
      staff_request(path, status: :bad_request)
    end
  end

  test "a stale catalog or role after upload cannot attach any proof, and a failed audit rolls back" do
    original = input
    @cert.update!(name: "应急培训证")
    upload(original, :conflict)
    [ -> { @cert.update!(enabled: false) }, -> { @taker.update!(status: 3) } ].each do |change|
      body = input
      callback = ->(_event) { change.call }
      assert_no_difference([ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ]) do
        ActiveSupport::Notifications.subscribed(callback, "service_upload.active_storage") { upload(body, :conflict) }
      end
      @cert.update!(enabled: true)
    end
    @taker.update!(status: 1)
    @headers = switch(@token)
    callback = ->(log) { raise Catalog::Error if log.source == "user" && log.category == "personnel" }
    begin
      Log.set_callback(:create, :before, callback)
      assert_no_difference([ "Log.count", "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ]) do
        upload(input, :conflict)
        set_preference(project, false, :conflict)
      end
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_equal 2, @item.reload.status
    assert project["accepting"]
    assert_empty submissions
  end

  test "invalid payloads, copied credentials, edited protected fields, demo and removed identity cannot write" do
    old = ENV["STARTER_DEMO_MODE"]
    body = input
    [ { status: 1 }, { reviewed: true }, { reviewer_id: @operator.id }, { taker_id: @taker.id },
      { area_id: @area.id }, { revision: "bad" }, { skill_id: "1" }, { attachment_ids: [] }, { proof: true } ].each do |patch|
      post_json(SUBMIT, body.merge(patch), :bad_request)
    end
    upload(body.merge(effective: true), :unprocessable_content)
    upload(body, :unprocessable_content, file: fixture_file_upload("storage.png", "image/jpeg"))
    upload(body, :bad_request, extra: { actor_id: 1 })
    post staff_path(SUBMIT), params: body.to_json.sub("{", '{"skill_id":1,'), headers: @headers.merge("CONTENT_TYPE" => "application/json")
    assert_response :bad_request
    path = "#{PROJECTS}/#{@service.id}/preference"
    change = { revision: project["revision"], accepting: false }
    [ { status: 1 }, { accepting: "true" }, { blocked: false }, { approved_service_ids: [] }, { area_ids: [] }, { id: 1 } ].each do |bad|
      post_json(path, change.merge(bad), :bad_request)
    end
    staff_request(DETAILS, headers: {}, status: :unauthorized)
    staff_request(DETAILS, headers: @buyer_headers, app: @apps.first, status: :conflict)
    staff_request(DETAILS, app: @apps.first, status: :unauthorized)
    device = switch(token_for(@binding))
    post_json(path, change, :conflict, headers: device)
    post_json(SUBMIT, body, :conflict, headers: device)
    switch(@token, "user")
    staff_request(DETAILS, status: :conflict)
    @headers = device
    ENV["STARTER_DEMO_MODE"] = "1"
    post_json(path, change, :unprocessable_content)
    post_json(SUBMIT, body, :unprocessable_content)
    assert_empty submissions
    assert project["accepting"]
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  private

  def details = safe(staff_request(DETAILS))
  def projects = safe(staff_request(PROJECTS))
  def project = projects["items"].find { |row| row["id"] == @service.id }
  def submissions = Log.where(source: "user", category: "personnel", target_type: "Taker", target_id: @taker.id).order(:id)
  def input = { revision: details["revision"], skill_id: @cert.id, expires_at: @future }

  def safe(data)
    refute_match(/林春风|13900000|内部|保留原值|未登记项|attachment_ids|proof\.bin|actor_id|reviewer_id|history|phone|audit|schedule|agreement/, response.body)
    data
  end

  def set_preference(previous, accepting, status = :ok)
    post_json("#{PROJECTS}/#{previous['id']}/preference", { revision: previous["revision"], accepting: accepting }, status)
  end

  def post_json(path, body, status, headers: @headers)
    safe(staff_request(path, body, headers: headers, status: status))
  end

  def upload(body, status = :ok, file: fixture_file_upload("cover.jpg", "image/jpeg"), extra: {})
    post staff_path(SUBMIT), headers: @headers, params: { payload: body.to_json, photo: file }.merge(extra)
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal [ "[FILTERED]", "[FILTERED]" ], request.filtered_parameters.values_at("payload", "photo")
    safe(response.parsed_body) unless response.body.empty?
  end

  def decide(action)
    change = TakerQualification.new(@operator, @taker.reload, @item.reload)
    change.review!(token: change.token, decision: action, verified: "1", reason: "请重新提交")
  end
end
