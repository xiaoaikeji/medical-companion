require "test_helper"

class MiniProgramOnboardingTest < ActionDispatch::IntegrationTest
  BODY = "仅供自动化测试的虚构文档\n样本甲".freeze

  setup do
    @program, @second = %w[松城 样城].map do |name|
      App.create!(provider: "wechat", status: "active", nickname: name, appid: "wx#{SecureRandom.hex(8)}")
    end
    @owner = User.create!(platform: "wechat")
    @binding = UserApp.create!(user: @owner, app: @program, openid: SecureRandom.hex)
    @headers = auth(@binding)
    @path = "/api/apps/wechat/#{@program.appid}/staff/application"
    @operator = create_authorized_admin!(username: "apply_operator", role: "operator")
    @main = area(1)
    @district = area(2, @main)
    @other = area(3)
    @manual = skill("资质甲", true)
    @ordinary = skill("技能乙", false)
    @expiry = 4.months.from_now.beginning_of_minute.utc.iso8601(3)
  end

  teardown do
    ActiveStorage::Blob.where(filename: %w[agreement.bin proof.bin]).each { |blob| blob.service.delete(blob.key) }
  end

  test "closed by default, no arbitrary setting, upload ID, stale or unauthorized release can open entry" do
    assert_equal({ "entry" => "closed", "can_apply" => false }, options_page)
    support = create_authorized_admin!(username: "apply_cs", role: "customer_service")
    assert_raises(Directory::Change::Denied) { TakerAgreement.current(support) }
    assert_raises(TakerAgreement::Unavailable) { publish(nil) }
    [ "", " \n ", "ab\x00c", "\xff".b, "a" * (TakerAgreement::MAX_BYTES + 1), { id: 1 } ].each do |body|
      assert_raises(TakerAgreement::Unavailable) { publish(body) }
    end
    assert_empty ActiveStorage::Blob.where(filename: "agreement.bin")
    booking = Setting.create!(key: "booking", settings: { taker_apply: true, patient_limit: 19 })
    fake = { version: "v3", attachment_id: 1 }
    operation = Setting.create!(key: "operations", settings: { agreements: { taker: fake, other: fake }, forecast: { minutes: 9 } })
    assert_equal "agreement_unavailable", options_page["entry"]
    version = TakerAgreement.current(@operator)[:revision]
    publish(BODY, enabled: false)
    assert_equal "closed", options_page["entry"]
    assert_raises(Directory::Change::Conflict) { publish("样本乙", revision: version) }
    booking.update!(settings: booking.reload.settings.merge("taker_apply" => true))
    assert_equal "agreement_unavailable", options_page["entry"]
    booking.update!(settings: booking.settings.merge("taker_apply" => false))
    publish(nil)
    assert_equal "open", options_page["entry"]
    assert_equal 19, booking.reload.settings["patient_limit"]
    assert_equal fake.deep_stringify_keys, operation.reload.settings.dig("agreements", "other")
    assert_equal 9, operation.settings.dig("forecast", "minutes")
    assert_equal 1, operation.taker_agreements_attachments.size
    blob = operation.taker_agreements_blobs.sole
    assert_equal "application/octet-stream", blob.content_type
    refute_includes blob.download, BODY.b
    assert_equal 2, Log.where(action: TakerAgreement::ACTION, actor_id: @operator.id).count
    grant = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    version = TakerAgreement.current(@operator)[:revision]
    grant.update!(settings: grant.settings.merge("app_ids" => [ @program.id ]))
    assert_raises(Directory::Change::Denied) { publish(BODY, revision: version) }
  end

  test "catalog honors configured skills, open areas and the exact login, with no internal data" do
    publish
    skill("未启用", true).update!(enabled: false)
    skill("未配置", false).update!(rules: { "proof_required" => false })
    area(4, @main).update!(enabled: false)
    assert_equal "open", read("")["entry"]
    page = options_page
    assert_equal [ @main.id, @district.id, @other.id ], page.fetch("areas").pluck("id")
    assert_equal [ @main.id ], page.fetch("areas").second["ancestors"]
    assert_equal [ @manual.id, @ordinary.id ], page.fetch("skills").pluck("id")
    assert_equal @manual.rules, page.fetch("skills").first.fetch("requirements")
    refute_match(/未配置|未启用|内部|样本|attachment|user_id|phone|https?:/i, response.body)
    document = agreement(page)
    assert_equal BODY, document.fetch("body")
    assert_equal page.fetch("agreement_version"), document.fetch("version")
    assert_equal 1, Log.where(actor_id: @owner.id, action: "taker.read_agreement").count
    read("/agreement", :conflict)
    read("/agreement?version=1", :bad_request)
    read("/options?user_id=#{@owner.id}", :bad_request)
    read("/agreement?revision=#{page['revision']}&revision=#{page['revision']}", :bad_request)
    get "#{@path}/options"
    assert_response :unauthorized
    headers = auth(@binding)
    refute_equal page.fetch("revision"), options_page(headers)["revision"]
    read("/agreement?revision=#{page['revision']}", :conflict, headers)
    get @path.sub(@program.appid, @second.appid) + "/options", headers: @headers
    assert_response :unauthorized
    @ordinary.update!(enabled: false)
    @manual.update!(enabled: false)
    assert_equal({ "entry" => "catalog_unavailable", "can_apply" => false }, options_page)
    assert_equal "catalog_unavailable", read("")["entry"]
  end

  test "first application binds the owner only, creates no staff authority and is never duplicated" do
    publish
    other = Taker.create!(area: @main, phone: "00000000000", name: "同手机", nickname: "既有")
    input = details
    assert_difference([ "Taker.count", "TakerSkill.count" ]) { submit(input) }
    row = Taker.live.where(user_id: @owner.id).sole
    assert_equal [ @main.id, [ @district.id ], 0 ], [ row.area_id, row.area_ids, row.status ]
    refute_includes row.nickname, input[:name]
    assert_nil other.reload.user_id
    refute row.audit.key?("reviewer_id")
    assert_equal input[:agreement_version], row.audit.fetch("agreement_version")
    assert_equal row.applied_at, Time.iso8601(row.audit.fetch("agreed_at"))
    assert row.taker_skills.sole.effective_at?(Time.current)
    assert_equal false, row.taker_skills.sole.details["reviewed"]
    assert_equal 1, Log.where(action: "taker.apply", actor_id: @owner.id, source: "user", target_id: row.id).count
    refute_match(/测试申请|00000000000|虚构文档|attachment_ids|confirmation|proof\.bin/, Log.all.pluck(:details).to_json)
    assert_no_difference([ "Taker.count", "TakerSkill.count", "Log.count" ]) { submit(input, :conflict) }
    assert_equal "existing", options_page["entry"]
    progress = read("")
    assert_equal [ 0, false ], progress.values_at("status", "can_enter")
    assert_equal input[:agreement_version], read("/agreement").fetch("version")
    publish("虚构测试样本乙")
    publish(nil, enabled: false)
    assert_equal BODY, read("/agreement")["body"]
    assert_equal 2, Setting.find_by!(key: "operations").taker_agreements_attachments.count
    operator_decision(row, "decline")
    assert read("")["can_resubmit"]
    post "#{@path}/resubmit", headers: @headers, params: { revision: read("").fetch("revision"), confirm: true }, as: :json
    assert_response :success
    operator_decision(row, "admit")
    assert_equal 4, row.reload.status
    assert_equal BODY, read("/agreement").fetch("body")
    other_owner = auth(UserApp.create!(app: @program, user: User.create!(platform: "wechat"), openid: SecureRandom.hex))
    read("/agreement", :conflict, other_owner)
    row.update!(deleted_at: Time.current)
    assert_equal "archived", options_page["entry"]
    read("/agreement", :conflict)
  end

  test "explicit buyer role must be refreshed after binding and the staff role cannot use the buyer path" do
    publish
    token = @headers.fetch("Authorization").delete_prefix("Bearer ")
    role = MiniProgramRole.new(@binding.reload, token)
    @headers["X-Role-Version"] = role.state.fetch(:role_version)
    submit(details)
    read("/options", :conflict)
    @headers["X-Role-Version"] = MiniProgramRole.new(@binding.reload, token).state.fetch(:role_version)
    assert_equal 0, read("")["status"]
    row = Taker.live.where(user_id: @owner.id).sole
    operator_decision(row, "admit")
    role = MiniProgramRole.new(@binding.reload, token)
    switched = role.switch!("staff", role.state[:role_version])
    @headers["X-Role-Version"] = switched.fetch(:role_version)
    read("/agreement", :conflict)
    @headers.delete("X-Role-Version")
    read("/options", :conflict)
  end

  test "proofs are grouped by skill, bound to the reserved person and require the original reviewer" do
    publish
    input = with_proof(details, 2)
    input[:skills] << { skill_id: @ordinary.id, photo_count: 1 }
    upload(input, [ jpg, png, jpg ])
    row = Taker.live.where(user_id: @owner.id).sole
    first, second = row.taker_skills.order(:id).to_a
    assert_equal [ @manual.id, 0, 2 ], [ first.skill_id, first.status, first.proof_ids.size ]
    assert_equal [ @ordinary.id, 1, 1 ], [ second.skill_id, second.status, second.proof_ids.size ]
    assert_equal %w[image/jpeg image/png], first.proof_ids.map { |id| TakerProof.read(first, id).first }
    assert_equal @expiry, first.expires_at.utc.iso8601(3)
    assert_nil second.expires_at
    assert_raises(ActiveRecord::RecordNotFound) { TakerProof.read(second, first.proof_ids.first) }
    assert_raises(MediaUpload::Invalid) { TakerProof.unpack(first.proofs_attachments.first, TakerProof.scope(row.id, second.skill_id)) }
    assert_nil first.history.first["actor_id"]
    review = TakerQualification.new(@operator, row, first)
    review.review!(token: review.token, decision: "approve", verified: "1")
    assert first.reload.effective_at?(Time.current)
    assert_equal 0, row.reload.status
    assert_no_difference("ActiveStorage::Blob.count") { upload(input, [ jpg, png, jpg ], :conflict) }
  end

  test "strict assent, server-owned fields, effective dates, ranges, skill IDs and upload counts" do
    publish
    input = details
    ordinary = input[:skills].sole
    assert_no_difference([ "Taker.count", "TakerSkill.count", "ActiveStorage::Blob.count" ]) do
      [ { agree: "true" }, { agree: false }, { confirmation: "0" * 64 }, { agreement_version: "v3" },
        { name: "" }, { name: "x\n" }, { phone: "x" }, { phone: 1234 }, { area_id: @other.id },
        { area_ids: [ @district.id, @district.id ] }, { area_ids: [ @main.id ] }, { skills: [] },
        { skills: [ ordinary, ordinary ] }, { skills: [ ordinary.merge(skill_id: 9_000) ] },
        { skills: [ ordinary.merge(skill_id: @manual.id, expires_at: @expiry) ] },
        { skills: [ ordinary.merge(expires_at: "2026-02-30T00:00:00.000Z") ] }, { skills: [ ordinary.merge(photo_count: 1) ] },
        { skills: [ ordinary.merge(expires_at: 1.hour.ago.beginning_of_minute.utc.iso8601(3)) ] },
        { skills: [ ordinary.merge(photo_count: 6) ] }, { skills: [ ordinary.merge(attachment_ids: [ 1 ]) ] },
        { user_id: @owner.id }, { taker_id: 1 }, { nickname: "自选" }, { status: 1 }, { approved: true },
        { audit: {} }, { note: "测试" }, { profile: {} }, { applied_at: Time.current }, { reviewed: true }
      ].each { |fields| submit(input.merge(fields), :unprocessable_content) }
      upload(input, [ jpg ], :unprocessable_content)
      upload(with_proof(input).tap { |data| data[:skills].first.delete(:expires_at) }, [ png ], :unprocessable_content)
      upload(with_proof(input, 2), [ jpg, fixture_file_upload("storage.png", "image/jpeg") ], :unprocessable_content)
      post @path, headers: @headers, params: { payload: input.to_json, photo: jpg }
      assert_response :bad_request
      post @path, headers: @headers.merge("Content-Type" => "application/json"),
        params: input.to_json.sub("{", '{"agree":false,')
      assert_response :bad_request
    end
  end

  test "an old page cannot submit across releases, login, role, app, area, skill change or closure" do
    publish
    input = details
    alt = UserApp.create!(user: @owner, app: @second, openid: SecureRandom.hex)
    foreign = UserApp.create!(user: User.create!(platform: "wechat"), app: @program, openid: SecureRandom.hex)
    [ auth(@binding), auth(foreign), @headers.merge("X-Role-Version" => "9" * 64) ].each do |headers|
      submit(input, :conflict, headers)
    end
    post @path.sub(@program.appid, @second.appid), headers: auth(alt), params: input, as: :json
    assert_response :conflict
    @district.update!(enabled: false)
    submit(input, :conflict)
    @district.update!(enabled: true)
    input = details
    @ordinary.update!(rules: @ordinary.rules.merge("review_required" => true))
    submit(input, :conflict)
    input = details
    publish("样本乙")
    submit(input, :conflict)
    input = details
    publish(nil, enabled: false)
    submit(input, :conflict)
    publish(nil)
    submit(input, :conflict)
    assert_empty Taker.live.where(user_id: @owner.id)
  end

  test "changing the agreement pointer, ciphertext or release audit cannot turn an attachment into a release" do
    publish
    input = details
    operations = Setting.find_by!(key: "operations")
    release = operations.settings
    operations.update!(settings: release.deep_merge("agreements" => { "taker" => { "attachment_id" => -1 } }))
    assert_equal "agreement_unavailable", options_page["entry"]
    submit(input, :conflict)
    operations.update!(settings: release)
    blob = operations.taker_agreements_blobs.sole
    packed = blob.download
    blob.service.upload(blob.key, StringIO.new("broken"))
    assert_equal "agreement_unavailable", options_page["entry"]
    blob.service.upload(blob.key, StringIO.new(packed))
    assert_equal "open", options_page["entry"]
    Log.where(action: TakerAgreement::ACTION).delete_all
    assert_equal "agreement_unavailable", options_page["entry"]
    submit(input, :conflict)
  end

  test "late switch, eligibility loss, session revocation and audit rollback discard all temporary images" do
    publish
    input = with_proof(details)
    booking = Setting.find_by!(key: "booking")
    assert_no_difference([ "Taker.count", "TakerSkill.count", "ActiveStorage::Blob.count" ]) do
      on_creation(ActiveStorage::Blob, ->(_) { booking.update!(settings: { "taker_apply" => false }) }) do
        upload(input, [ jpg ], :conflict)
      end
      booking.update!(settings: { "taker_apply" => true })
      skill = @manual
      on_creation(ActiveStorage::Blob, ->(_) { skill.update!(enabled: false) }) do
        upload(input, [ jpg ], :conflict)
      end
      skill.update!(enabled: true)
      input = with_proof(details)
      on_creation(Log, ->(log) { raise ActiveRecord::RecordInvalid.new(log) if log.action == "taker.apply" }) do
        upload(input, [ jpg ], :unprocessable_content)
      end
      binding = @binding
      on_creation(ActiveStorage::Blob, ->(_) { binding.update!(status: "disabled") }) do
        upload(input, [ jpg ], :forbidden)
      end
    end
    assert_empty Log.where(action: %w[taker.apply taker.submit])
  end

  test "failed publication and document-read audit never publish or disclose a replacement" do
    publish
    original = options_page
    keys = []
    on_creation(ActiveStorage::Blob, ->(blob) { keys << blob.key }) do
      on_creation(Log, ->(log) { raise ActiveRecord::RecordInvalid.new(log) if log.action == TakerAgreement::ACTION }) do
        assert_no_difference("ActiveStorage::Blob.count") do
          assert_raises(Directory::Change::Conflict) { publish("替换样本") }
        end
      end
    end
    refute ActiveStorage::Blob.service.exist?(keys.sole)
    assert_equal original, options_page
    on_creation(Log, ->(log) { raise ActiveRecord::RecordInvalid.new(log) if log.action == "taker.read_agreement" }) do
      read("/agreement?revision=#{original['revision']}", :unprocessable_content)
      refute_includes response.body, BODY
    end
    assert_equal BODY, agreement(original)["body"]
  end

  private

  def area(id, parent = nil)
    Area.create!(src: "local", src_id: id, name: "区域#{id}", fullname: "区域#{id}", enabled: true, parent: parent)
  end

  def skill(name, manual)
    Skill.create!(name: name, kind: manual ? 2 : 1, enabled: true, note: "内部备注", rules: Skill::CHECKS.keys.index_with { manual })
  end

  def auth(binding) = { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding).fetch(:token)}" }

  def publish(text = BODY, enabled: true, revision: TakerAgreement.current(@operator)[:revision])
    TakerAgreement.save!(@operator, revision: revision, enabled: enabled, text: text)
  end

  def options_page(headers = @headers) = read("/options", :ok, headers)
  def agreement(page) = read("/agreement?revision=#{page.fetch('revision')}")

  def read(suffix, status = :ok, headers = @headers)
    get @path + suffix, headers: headers
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    response.parsed_body
  end

  def details(document = agreement(options_page))
    { revision: document.fetch("revision"), confirmation: document.fetch("confirmation"), agree: true,
      agreement_version: document.fetch("version"), name: "测试申请", phone: "00000000000", area_id: @main.id,
      area_ids: [ @district.id ], skills: [ { skill_id: @ordinary.id, photo_count: 0 } ] }
  end

  def with_proof(input, count = 1)
    input.merge(skills: [ { skill_id: @manual.id, expires_at: @expiry, photo_count: count } ])
  end

  def jpg = fixture_file_upload("cover.jpg", "image/jpeg")
  def png
    file = fixture_file_upload("storage.png", "image/png")
    Rack::Test::UploadedFile.new(file.path, "application/octet-stream", true, original_filename: "wx.tmp")
  end

  def submit(input, status = :created, headers = @headers)
    post @path, headers: headers, params: input, as: :json
    assert_private_response(status)
  end

  def upload(input, files, status = :created)
    post @path, headers: @headers, params: { payload: input.to_json, photos: files }
    assert_private_response(status)
  end

  def assert_private_response(status)
    assert_response status
    refute_match(/测试申请|00000000000|证明图片|attachment|actor_id|user_id|reviewer|confirmation|phone|https?:/i, response.body)
    response.parsed_body
  end

  def operator_decision(row, action)
    change = TakerDecision.new(@operator, row.reload)
    review = TakerReview.new(row, Admins::UserAccess.new(@operator))
    change.apply!(decision: action, verified: "1", token: change.token(action, review), reason: "请补正")
  end

  def on_creation(type, callback)
    type.set_callback(:create, :after, callback)
    yield
  ensure
    type.skip_callback(:create, :after, callback)
  end
end
