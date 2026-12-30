require "test_helper"

class TakerOperationsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @actor = create_authorized_admin!(username: "manager", role: "operator")
    @support = create_authorized_admin!(username: "desk", role: "customer_service")
    @user = User.create!(platform: "wechat", nickname: "晓云")
    @area = Area.create!(name: "泉州", fullname: "泉州市", src: "fj", src_id: 1)
    @row, @other = %w[杨云 赵茹].map { |name| Taker.create!(area: @area, name: name, nickname: name, phone: "13900007822") }
    @user.verify_mobile!(@row.phone)
    @skill = Skill.create!(name: "院内引导", kind: 1, enabled: true)
    @cert = Skill.create!(name: "急救员证", kind: 2, enabled: true, rules: Skill::CHECKS.keys.index_with { true })
    @future = 2.months.from_now.strftime("%Y-%m-%dT15:00")
    sign_in @actor
  end

  teardown do
    ActiveStorage::Blob.where(filename: "proof.bin").each { |blob| blob.service.delete(blob.key) }
  end

  test "exact lookup, confirmation and both app origins, with no phone inference or overwriting" do
    other = User.create!(platform: "wechat", nickname: "小蓉")
    other.verify_mobile!(@row.phone)
    get account_admins_taker_path(@row)
    titles = "main .gap-3 > section.card > .card-header .card-title"
    assert_equal %w[核对档案 查找微信用户], css_select(titles).map(&:text)
    assert_select "#binding_form_number.min-w-0 + button.flex-shrink-0"
    lookup(@row.phone)
    assert_select "#bind-form", count: 0
    lookup(@user.user_no)
    assert_select "#binding_form_number.form-control[disabled][value=?]:not([readonly]):not([name])", @user.user_no
    assert_equal %w[核对档案 查找微信用户 核对账号], css_select(titles).map(&:text)
    assert_select "#binding_form_number.min-w-0 + a.flex-shrink-0", text: "重新查找"
    assert_select "#bind-account .modal-dialog-scrollable #bind-account-description", text: /核实本人身份/
    assert_select "#bind-account .modal-footer .btn:not(.btn-lg)", count: 2
    assert_select "main .gap-3 > div.card [data-bs-target='#bind-account']", count: 1
    assert_select "#bind-account[data-action-dialog] #bind-form #binding_form_verified[required]:not([checked])"
    [ @row.phone, other.nickname, other.user_no ].each { |s| refute_includes response.body, s }
    form = { account_id: @user.id, token: css_select("#binding_form_token").first["value"], verified: "1" }
    bind(form.merge(verified: "0"))
    bind(form.merge(account_id: other.id))
    assert_nil @row.reload.user_id
    assert_difference("Log.where(action: 'taker.bind').count") { bind(form) }
    assert_equal [ @user.id, 0, {} ], [ @row.reload.user_id, @row.status, @row.audit ]
    assert_no_difference("Log.count") { bind(form) }
    lookup(@user.user_no, @other)
    assert_includes response.body, TakerBinding::OCCUPIED
    assert_select "#bind-form", count: 0
    get account_admins_taker_path(@row)
    assert_response :not_found
    %w[west east].each do |appid|
      app = App.create!(provider: "wechat", status: "active", appid: appid, appsecret: SecureRandom.hex)
      UserApp.create!(user: @user, app: app, openid: SecureRandom.hex)
      get admins_user_path(@user, app_id: app.id)
      assert_select "a[href=?]", admins_taker_path(@row, from_user: @user.id, back: { app_id: app.id })
    end
    get admins_operation_log_path(Log.find_by!(action: "taker.bind"))
    assert_includes response.body, "首次绑定"
    refute_includes response.body, @user.user_no
  end

  test "a stale account or profile and log failure never bind even on signed requests" do
    operation = TakerBinding.new(@actor, @row)
    form = { account_id: @user.id, token: operation.confirmation(@user), verified: "1" }
    @user.update!(nickname: "清风")
    bind(form)
    assert_nil @row.reload.user_id
    form[:token] = operation.confirmation(@user)
    with_failed_log { bind(form) }
    assert_nil @row.reload.user_id
    @row.update!(nickname: "小云")
    bind(form)
    assert_nil @row.reload.user_id
    @user.update!(status: "disabled")
    lookup(@user.user_no)
    assert_select "#bind-form", count: 0
  end

  test "a proof must be scoped to the current person and item, authenticated, encrypted and audited" do
    submit(@cert, proofs: [ photo ], expires_at: @future)
    assert_response :see_other
    item = @row.taker_skills.sole
    assert_equal 0, item.status
    attachment = item.proofs_attachments.sole
    assert_equal [ attachment.id ], item.proof_ids
    blob = attachment.blob
    assert_equal "proof.bin", blob.filename.to_s
    refute blob.download.start_with?("\xFF\xD8".b)
    path = proof_path(item)
    assert_difference("Log.where(action: 'taker.preview').count") { get path }
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "image/jpeg", response.media_type
    assert response.body.b.start_with?("\xFF\xD8".b)
    get proof_path(item, download: 1)
    assert_match(/attachment/, response.headers["Content-Disposition"])
    get proof_admins_taker_path(@other, skill_id: @cert.id, proof_id: attachment.id)
    assert_response :not_found
    get proof_admins_taker_path(@row, skill_id: @skill.id, proof_id: attachment.id)
    assert_response :not_found
    get api_user_avatar_path(blob.signed_id(purpose: :user_avatar))
    assert_response :not_found
    [ blob.key, "proof.bin", "cover.jpg", @row.phone, "attachment_ids" ].each do |value|
      refute_includes Log.where(category: "personnel").pluck(:details).to_json, value
    end
    with_failed_log { get path }
    assert_response :service_unavailable
    revoke
    get path
    assert_response :forbidden
    get proof_path(item, download: 1)
    assert_response :forbidden
  end

  test "support sees results only and direct access and withdrawn grants fail closed" do
    @row.update!(user: @user)
    submit(@cert, proofs: [ photo ], expires_at: @future)
    token = skill_token(@cert)
    sign_in @support
    [ admins_taker_path(@row), account_admins_taker_path(@other), qualification_admins_taker_path(@row, skill_id: @cert.id),
      proof_path(@row.taker_skills.sole) ].each do |path|
      get path
      assert_response :forbidden
    end
    lookup(@user.user_no, @other)
    assert_response :forbidden
    bind({ verified: "1" })
    assert_response :forbidden
    review("approve", token: token)
    assert_response :forbidden
    get admins_user_path(@user)
    assert_select "[role=group][aria-label='资质'] li", count: 1 do
      assert_select "[data-list-text]", text: "急救员证"
      assert_select ".badge", text: "待审核"
    end
    [ "证明图片", "proof_id", "review_skill", @row.name, "人员管理" ].each { |word| refute_includes response.body, word }
    sign_in @actor
    review("reject", token: token, reason: "补右侧页")
    sign_in @support
    get admins_user_path(@user)
    assert_select "[role=group][aria-label='资质'] li", count: 1 do
      assert_select "[data-list-text]", text: "急救员证"
      assert_select ".badge", text: "已驳回"
    end
    refute_includes response.body, "补右侧页"
    sign_in @actor
    revoke
    post submit_skill_admins_taker_path(@row, skill_id: @skill.id), params: { qualification: { token: token } }
    assert_response :forbidden
    assert_equal 2, @row.taker_skills.sole.status
  end

  test "manual review, rejection, supplement and renewal preserve each independent expiry" do
    submit(@skill)
    assert_equal "免审通过", @row.taker_skills.sole.result
    submit(@cert, proofs: [ photo ], expires_at: @future)
    item = @row.taker_skills.find_by!(skill: @cert)
    review("reject", reason: " ")
    assert_response :unprocessable_content
    assert_select "#reject[data-action-dialog][data-reopen] [data-dialog-error]", text: "请填写驳回原因"
    assert_select "#reject textarea[data-clear-on-cancel=true]"
    assert_select "#approve[data-action-dialog]:not([data-reopen])"
    review("reject", reason: "需补背面")
    assert_equal 2, item.reload.status
    assert_equal "需补背面", item.history.last["reason"]
    refute_includes Log.where(category: "personnel").pluck(:details).to_json, "需补背面"
    get qualification_admins_taker_path(@row, skill_id: @cert.id)
    assert_select "section.card #current-qualification-reason", text: /需补背面/
    assert_select "form.gap-3 > section.card .card-title", text: "补交材料"
    old_path = proof_path(item)
    submit(@cert, proofs: [ photo, photo ], expires_at: @future)
    get old_path
    assert_response :not_found
    token = skill_token(@cert)
    review("approve", verified: "0", token: token)
    assert_response :unprocessable_content
    assert_select "#approve[data-action-dialog][data-reopen] [data-dialog-error]"
    assert_select "#reject[data-reopen]", count: 0
    review("approve", token: token)
    assert_equal "审核通过", item.reload.result
    assert_no_difference("Log.count") { review("reject", token: token, reason: "晚到的审批") }
    old = [ item.proof_ids, item.expires_at ]
    later = 5.months.from_now.strftime("%Y-%m-%dT15:00")
    submit(@cert, proofs: [ photo ], expires_at: later)
    assert_equal "续证待审核", item.reload.renewal_result
    get admins_taker_path(@row)
    %w[qualifications review-history].each do |id|
      assert_equal %w[审核通过 续证待审核], css_select("##{id} [data-skill-id='#{@cert.id}'] .badge").map(&:text)
    end
    get qualification_admins_taker_path(@row, skill_id: @cert.id)
    column = "main .col-xl-8.gap-3"
    assert_equal [ @row.name, "当前记录", "本次续证" ], css_select("#{column} > section.card .card-title").map(&:text)
    assert_select ".page-header a[aria-label='返回档案']"
    assert_select "#{column} > div.card [data-bs-target='#approve']", count: 1
    assert_select "main aside > section.card .card-title", text: "办理记录"
    assert_equal old, [ item.proof_ids, item.expires_at ]
    assert item.effective_at?(item.expires_at - 1.second)
    refute item.effective_at?(item.expires_at)
    travel_to(item.expires_at + 1.minute) do
      assert_equal "已到期", item.result
      assert @row.taker_skills.find_by!(skill: @skill).effective_at?(Time.current)
      review("reject", reason: "材料缺页")
      assert_equal "续证已驳回", item.reload.renewal_result
      assert_equal old, [ item.proof_ids, item.expires_at ]
      submit(@cert, proofs: [ photo ], expires_at: later)
      review("approve")
      assert_equal "审核通过", item.reload.result
      assert_equal Time.zone.parse(later), item.expires_at
      refute_equal old.first, item.proof_ids
      assert_equal "approved", item.renewal["status"]
      get qualification_admins_taker_path(@row, skill_id: @cert.id)
      assert_select ".timeline .timeline-event", count: item.history.size
      assert_select ".timeline-event-icon", count: item.history.size
      assert_equal "续证审核通过", css_select(".timeline-event strong").first.text
      assert_select ".timeline-event-card", text: /驳回原因.*材料缺页/
      assert_select ".timeline-event-card", text: /经办人.*#{@actor.display_name}/
    end
    assert_equal 2, @row.taker_skills.count
    assert_equal [ nil, 0 ], [ @row.reload.user_id, @row.status ]
    @cert.update!(enabled: false)
    refute item.reload.effective_at?(Time.current)
    assert_equal "目录已停用", item.result
    assert_equal 1, item.status
  end

  test "a missing attachment invalidates the current result and the saved admission form" do
    submit(@cert, proofs: [ photo ], expires_at: @future)
    review("approve")
    item = @row.taker_skills.sole
    assert_equal "审核通过", @row.taker_skills.review_results.first.result
    get admins_taker_path(@row)
    token = css_select("#personnel-admit input[name='personnel_review[token]']").first["value"]
    item.proofs_attachments.delete_all
    assert_no_difference("Log.count") do
      post decide_admins_taker_path(@row), params: { personnel_review: { token: token, decision: "admit", verified: "1" } }
    end
    assert_equal 0, @row.reload.status
    assert_equal "待补核", @row.taker_skills.review_results.first.result
    get admins_taker_path(@row)
    assert_select "#personnel-admit", count: 0
    assert_includes response.body, "待补核"
  end

  test "automatic approvals require complete current materials, correct decoding and a fresh catalog" do
    @cert.update!(rules: @cert.rules.merge("review_required" => false))
    token = skill_token(@cert)
    invalid = [ { expires_at: @future }, { proofs: [ photo ] }, { proofs: [ photo ], expires_at: "2027-02-30T10:00" },
      { proofs: [ photo ], expires_at: "2000-01-01T10:00" },
      { proofs: [ photo, fixture_file_upload("storage.png", "image/jpeg") ], expires_at: @future },
      { proofs: [ photo ] * 6, expires_at: @future } ]
    invalid.each do |input|
      assert_no_difference([ "TakerSkill.count", "Log.count", "ActiveStorage::Blob.count" ]) do
        submit(@cert, **input, token: token)
      end
      assert_response :unprocessable_content
    end
    @cert.update!(name: "急救培训证明")
    data = { proofs: [ photo ], expires_at: @future }
    assert_no_difference("ActiveStorage::Blob.count") { submit(@cert, **data, token: token) }
    assert_empty @row.taker_skills
    submit(@cert, **data)
    assert_equal "免审通过", @row.taker_skills.sole.result
  end

  test "catalog disable, changed profile, duplicate form or audit failure cannot leave an orphan or a half review" do
    token = skill_token(@cert)
    action = -> { submit(@cert, proofs: [ photo ], expires_at: @future, token: token) }
    assert_no_difference([ "TakerSkill.count", "ActiveStorage::Attachment.count", "ActiveStorage::Blob.count" ]) do
      with_failed_log { action.call }
    end
    @row.update!(nickname: "杨姐")
    assert_no_difference("ActiveStorage::Blob.count") { action.call }
    token = skill_token(@cert)
    action.call
    assert_no_difference([ "Log.count", "ActiveStorage::Blob.count" ]) { action.call }
    with_failed_log { review("approve") }
    assert_equal 0, @row.taker_skills.sole.status
    review_token = skill_token(@cert)
    @cert.update!(enabled: false)
    assert_no_difference("Log.count") { review("approve", token: review_token) }
    assert_equal 0, @row.taker_skills.sole.status
  end

  test "blank records fill their tab without stretching the overview or removing registration" do
    get admins_taker_path(@row)
    assert_select ".tab-content.d-grid.flex-fill" do
      assert_select "#qualifications.flex-fill #skill_id"
      assert_select "#qualifications .empty-title", text: "暂无技能与资质登记记录"
      assert_select "#review-history .card.h-100 .empty-title", text: "暂无单项办理记录"
      assert_select "#overview .card.h-100", count: 0
      assert_select "[data-taker-pages]", count: 0
    end
    submit(@skill)
    get admins_taker_path(@row)
    assert_select "#qualifications .empty, #review-history .empty, #qualifications.flex-fill", count: 0
    assert_select "#review-history .card-header a.btn:not(.btn-sm)[href='#admission']"
    assert_select "[data-skill-id=?]", @skill.id.to_s, count: 2
  end

  test "opening an item from review history preserves the tab and list context" do
    submit(@cert, proofs: [ photo ], expires_at: @future)
    context = { q: "杨", page: 2 }
    get admins_taker_path(@row, context)
    item = context.merge(skill_id: @cert.id, via: "history")
    assert_select "#review-history a[href=?]", qualification_admins_taker_path(@row, item)
    assert_select "#qualifications [data-taker-pages], #review-history [data-taker-pages]", count: 2
    get qualification_admins_taker_path(@row, item)
    back = admins_taker_path(@row, context.merge(anchor: "review-history"))
    assert_select "a[href=?]", back
    assert_select "#approve-form[action=?]", review_skill_admins_taker_path(@row, item)
    post review_skill_admins_taker_path(@row, item),
      params: { qualification: { token: css_select("#approve-form input[name='qualification[token]']").first["value"], decision: "approve", verified: "1" } }
    assert_redirected_to back
  end

  test "nested qualification pages preserve the original user filters and pagination" do
    @row.update!(user: @user)
    context = { from_user: @user.id, back: { page: 2, q: "云" } }
    get qualification_admins_taker_path(@row, context.merge(skill_id: @skill.id))
    assert_select "a[href=?]", admins_taker_path(@row, context)
    post submit_skill_admins_taker_path(@row, context.merge(skill_id: @skill.id)),
      params: { qualification: { token: css_select("#qualification_token").first["value"], effective: "1" } }
    assert_redirected_to admins_taker_path(@row, context)
    follow_redirect!
    assert_select "a[href=?]", admins_user_path(@user, context[:back])
  end

  test "disabling the catalog requires confirmation of personnel impact and preserves results on restore" do
    form = { enabled: "0", revision: @skill.revision }
    submit(@skill)
    item = @row.taker_skills.sole
    get admins_skills_path
    assert_select "#disable_skill_#{@skill.id}", text: /个人记录保留/
    patch status_admins_skill_path(@skill), params: { skill: form }
    assert @skill.reload.enabled?
    patch status_admins_skill_path(@skill), params: { skill: form.merge(registered: "1") }
    refute @skill.reload.enabled?
    refute item.reload.effective_at?(Time.current)
    patch status_admins_skill_path(@skill), params: { skill: { enabled: "1", revision: @skill.revision } }
    assert item.reload.effective_at?(Time.current)
    assert_equal 1, item.history.size
  end

  test "image size, decoding, metadata removal and missing originals are enforced" do
    file = photo
    file.define_singleton_method(:size) { 10.megabytes + 1 }
    assert_raises(MediaUpload::Invalid) { TakerProof.new(file, @row.id, @cert.id).validate! }
    Tempfile.create([ "training", ".jpg" ]) do |tmp|
      file = ActionDispatch::Http::UploadedFile.new(tempfile: tmp, filename: "record.jpg", type: "image/jpeg")
      tmp.binmode
      tmp.write("\xFF\xD8\xFF\xE0broken".b)
      tmp.flush
      assert_raises(MediaUpload::Invalid) { TakerProof.new(file, @row.id, @cert.id).create_blob! }
      MiniMagick.convert do |command|
        command << file_fixture("cover.jpg").to_s
        command.set("comment", "sensitive-marker")
        command << tmp.path
      end
      tmp.reopen(tmp.path, "rb")
      assert_includes tmp.read.b, "sensitive-marker"
      item = @row.taker_skills.build(skill: @cert)
      op = TakerQualification.new(@actor, @row, item)
      op.submit!(proofs: [ file ], expires_at: @future, token: op.token)
    end
    item = TakerSkill.find_by!(taker: @row, skill: @cert)
    get proof_path(item)
    assert_response :success
    refute_includes response.body.b, "sensitive-marker"
    blob = item.proofs_attachments.sole.blob
    blob.service.delete(blob.key)
    assert_no_difference("Log.count") { review("approve") }
    assert_response :unprocessable_content
    assert_equal 0, item.reload.status
  end

  test "archived personnel no longer block an account and revocation invalidates confirmation" do
    @other.update!(user: @user, deleted_at: Time.current)
    lookup(@user.user_no)
    token = css_select("#binding_form_token").first["value"]
    form = { token: token, account_id: @user.id, verified: "1" }
    revoke
    bind(form)
    assert_response :forbidden
    assert_nil @row.reload.user_id
    sign_in create_authorized_admin!(username: "director")
    bind(form)
    assert_nil @row.reload.user_id
    lookup(@user.user_no)
    bind(form.merge(token: css_select("#binding_form_token").first["value"]))
    assert_equal @user.id, @row.reload.user_id
    assert_equal @user.id, @other.reload.user_id
  end

  test "the time field uses the themed picker and round-trips exact minutes including midnight" do
    get qualification_admins_taker_path(@row, skill_id: @cert.id)
    assert_select "form.gap-3 > section.card .card-title", text: "登记材料"
    assert_select "form.gap-3 > section.card [data-proof-upload]", count: 1
    assert_select "form.gap-3 > div.card [data-admin-submit]", count: 1
    assert_select "#qualification_expiry_time[type=text][data-bs-toggle=dropdown][required]"
    assert_select "#qualification_expiry_time_picker.dropdown-menu.w-100.min-w-0"
    assert_select "#qualification_expiry_time_picker [data-time-column]", count: 2
    assert_select "#qualification_expiry_time_picker [data-time-column] button", count: 84
    assert_select "input[type=time]", count: 0
    day = 3.days.from_now.to_date.iso8601
    submit(@cert, expires_at: "#{day}T24:00", proofs: [ photo ])
    assert_response :unprocessable_content
    assert_select "#qualification_expiry_date[value=?]", day
    assert_select "#qualification_expiry_time[value=?]", "24:00"
    assert_empty @row.taker_skills
    submit(@cert, expires_at: "#{day}T00:00", proofs: [ photo ])
    assert_response :see_other
    assert_equal Time.zone.parse(day), @row.taker_skills.sole.expires_at
    get qualification_admins_taker_path(@row, skill_id: @skill.id)
    assert_select "#qualification_expiry_time:not([required])"
  end

  private

  def lookup(value, row = @row)
    post account_admins_taker_path(row), params: { binding_form: { number: value } }
  end

  def bind(data)
    post bind_account_admins_taker_path(@row), params: { binding_form: data }
  end

  def skill_token(skill)
    get qualification_admins_taker_path(@row, skill_id: skill.id)
    assert_response :success
    css_select("input[name='qualification[token]']").first["value"]
  end

  def submit(skill, token: skill_token(skill), **fields)
    fields[:expiry_date], fields[:expiry_time] = fields.delete(:expires_at).to_s.split("T")
    post submit_skill_admins_taker_path(@row, skill_id: skill.id),
      params: { qualification: { token: token, effective: "1" }.merge(fields) }
  end

  def review(decision, token: skill_token(@cert), **fields)
    post review_skill_admins_taker_path(@row, skill_id: @cert.id),
      params: { qualification: { token: token, decision: decision, verified: "1" }.merge(fields) }
  end

  def photo = fixture_file_upload("cover.jpg", "image/jpeg")

  def proof_path(item, **options)
    proof_admins_taker_path(@row, skill_id: item.skill_id, proof_id: item.proof_ids.first, **options)
  end

  def revoke
    grant = Setting.find_by!(key: "admin_user_access:#{@actor.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => []))
  end

  def with_failed_log
    failure = ->(log) { raise ActiveRecord::RecordNotSaved if log.category == "personnel" }
    Log.set_callback(:create, :before, failure)
    assert_no_difference("Log.count") { yield }
  ensure
    Log.skip_callback(:create, :before, failure)
  end
end
