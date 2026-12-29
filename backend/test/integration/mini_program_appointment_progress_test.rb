require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class MiniProgramAppointmentProgressTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService
  Materials = Appointments::Materials
  Flow = Appointments::Completion

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
  end

  test "no requirements only after an actual checklist and never after service starts" do
    @row = booked(accept: false)
    denied(:materials)
    accept
    assert_equal [ "none", [], [], [], nil ], checklist
    begin_service
    denied(:materials)
  end

  test "unconfirmed requirements are not none and missing documents can also await consent" do
    @settings.update!(settings: @settings.settings.merge("material_minutes" => 60))
    book_with_documents(@same)
    denied(:materials)
    Materials.confirm!(@desk, @row.id, version: version, required: [ 1, 2 ], to_view: [ 2 ])
    deadline = Time.iso8601(@row.reload.details.dig("materials", "due_at")).utc.iso8601(3)
    expected = [ "missing", [ 1, 2 ], [ 1, 2 ], [ 2 ], deadline ]
    assert_equal expected, checklist
    travel 61.minutes
    assert_equal expected, checklist
    assert_nil @row.reload.details.dig("materials", "overdue_at")
  end

  test "acceptance, consent and revocation follow the current grant even across the buyer's apps" do
    book_with_documents
    Materials.confirm!(@desk, @row.id, version: version, required: [ 1, 2 ], to_view: [ 2 ])
    assert_equal [ "waiting", [ 1, 2 ], [], [ 2 ], nil ], checklist
    accept
    assert_equal [ "consent", [ 1, 2 ], [], [ 2 ], nil ], checklist
    decide(true)
    assert_equal [ "ready", [ 1, 2 ], [], [], nil ], checklist(app: @apps.last)
    decide(false)
    assert_equal [ "consent", [ 1, 2 ], [], [ 2 ], nil ], checklist
    decide(true)
    @patient.update_column(:insurance_revision, @patient.insurance_revision + 1)
    denied(:materials)
  end

  test "stale location, assignment and unverified material types fail closed" do
    book_with_documents
    accept
    Materials.confirm!(@desk, @row.id, version: version, required: [ 1 ], to_view: [ 1 ])
    original = @row.reload.details
    @row.update_column(:details, original.merge("location_revision" => 1))
    denied(:materials)
    @row.update_column(:details, original.deep_merge("assignment" => { "attempt_no" => "old" }))
    denied(:materials)
    @row.update_column(:details, original.deep_merge("materials" => { "required_documents" => [ 3 ] }))
    mismatch(:materials)
  end

  test "a stored grant prompt cannot override the actual assignment window" do
    book_with_documents
    Materials.confirm!(@desk, @row.id, version: version, required: [ 1 ], to_view: [ 1 ])
    before = @row.reload.details
    @row.update_column(:details, before.deep_merge("materials" => { "progress" => "consent" }))
    denied(:materials)
    @row.update_column(:details, before)
    accept
    @row.update_column(:details, @row.details.deep_merge("materials" => { "progress" => "waiting" }))
    denied(:materials)
  end

  test "normal completion exposes only the buyer summary, not feedback or reminders" do
    serving(cash: true)
    denied(:completion)
    submit_end
    ended = Time.current.utc.iso8601(3)
    assert_equal [ "pending_completion", "待用户确认完成", ended, (Time.current + 24.hours).utc.iso8601(3), nil, nil, false, false ],
      completion(app: @apps.last)
    assert_equal "pending", @row.reload.fulfillment["reminder"]
    travel 2.hours
    assert_equal :completed, Flow.confirm!(@b, @row.id, version: version)
    assert_equal [ "completed", "已完成", ended, nil, Time.current.utc.iso8601(3), (Time.current + 15.days).utc.iso8601(3), true, false ],
      completion
    @row.reload.fulfillment["attempt_no"] = "old"
    @row.update_column(:details, @row.details)
    denied(:completion)
  end

  test "conflicting official completion times and partial outcomes cannot confirm service" do
    serving
    submit_end
    assert_raises(ActiveRecord::CheckViolation) do
      Order.transaction(requires_new: true) { @row.update_column(:completed_at, Time.current) }
    end
    original = @row.reload.details
    @row.update_column(:details, original.deep_merge("fulfillment" => { "completion_method" => "confirmed" }))
    mismatch(:completion)
    @row.update_column(:details, original)
    assert_equal :completed, Flow.confirm!(@b, @row.id, version: version)
    completed = @row.reload.completed_at
    assert_raises(ActiveRecord::CheckViolation) do
      Order.transaction(requires_new: true) { @row.update_column(:completed_at, nil) }
    end
    @row.reload.update_column(:completed_at, completed - 1.minute)
    mismatch(:completion)
    @row.update_columns(completed_at: completed, details: @row.details.deep_merge("fulfillment" => { "completion_method" => "partial" }))
    mismatch(:completion)
  end

  test "a read never pauses, resumes or runs automatic completion by itself" do
    serving
    submit_end
    travel 2.hours
    change_case("submitted_at")
    paused = progress(:completion)
    assert_equal [ "pending_completion", nil, true ], paused.values_at("state", "due_at", "paused")
    travel 1.hour
    change_case("withdrawn_at")
    due = (Time.current + 22.hours).utc.iso8601(3)
    assert_equal [ due, false ], progress(:completion).values_at("due_at", "paused")
    travel 22.hours
    assert_equal "pending_completion", progress(:completion)["state"]
    AppointmentCompletionWorker.new.perform
    assert_equal "completed", progress(:completion)["state"]
  end

  test "interruption is pending until partial service has really been processed" do
    serving
    travel 2.hours
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
    before = progress(:completion)
    assert_equal [ "pending_completion", nil, nil, false, true ], before.values_at("state", "due_at", "completed_at", "after_sales", "paused")
    Flow.handle!(@desk, @row.id, version: version, decision: "partial", checks: %w[parties service],
      note: "已向双方核对实际情况", refund: "0", commission: "120")
    after = progress(:completion)
    assert_equal [ "completed", "提前结束，已处理", true, false ], after.values_at("state", "label", "after_sales", "paused")
  end

  test "the current assignee and another buyer cannot read a live checklist or a completion" do
    @row = booked
    assert_equal "none", progress(:materials)["progress"]
    deny_non_owners(:materials)
    begin_service
    submit_end
    assert_equal "pending_completion", progress(:completion)["state"]
    deny_non_owners(:completion)
  end

  test "only a valid session, original number and empty query and body are accepted" do
    serving
    extra = reserve
    primary = auth
    %i[materials completion].each do |kind|
      get path(kind)
      assert_response :unauthorized
      get path(kind, app: @apps.last), headers: primary
      assert_response :unauthorized
      [ extra.order_no, "000000000000", @row.id.to_s, "#{@row.order_no}.json" ].each do |number|
        get path(kind, number: number), headers: primary
        assert_response :not_found
      end
      get path(kind), headers: primary, params: { user_id: @other.id }
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
      get path(kind), headers: primary, env: { "RAW_POST_DATA" => '{"number":"1"}' }
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
    end
  end

  private

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(kind, app: @apps.first, number: @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/#{kind}"
  end

  def denied(kind)
    get path(kind), headers: auth
    assert_response :not_found
    assert_empty response.body
  end

  def mismatch(kind)
    get path(kind), headers: auth
    assert_response :conflict
    assert_equal "progress_mismatch", response.parsed_body["code"]
  end

  def deny_non_owners(kind)
    [ [ @other, @apps.first ], [ @worker, @apps.last ] ].each do |user, app|
      get path(kind, app: app), headers: auth(user, app)
      assert_response :not_found
      assert_empty response.body
    end
  end

  def progress(kind, app: @apps.first)
    headers = auth(@buyer, app)
    read = -> { get path(kind, app: app), headers: headers }
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      assert_no_queries_match(/SELECT\s+(?:"patients"\.\*|[^;]*"(?:id_number|insurance_number)")\s+FROM\s+"patients"/i, &read)
    end
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    body = response.parsed_body
    expected = if kind == :materials
      %w[due_at missing number pending progress required version]
    else
      %w[after_sales completed_at due_at ended_at label number paused review_due_at state version]
    end
    assert_equal expected, body.keys.sort
    assert_equal [ @row.order_no, version ], body.values_at("number", "version")
    body
  end

  def checklist(**options)
    progress(:materials, **options).values_at("progress", "required", "missing", "pending", "due_at")
  end

  def completion(**options)
    progress(:completion, **options).values_at("state", "label", "ended_at", "due_at", "completed_at", "review_due_at", "after_sales", "paused")
  end

  def book_with_documents(person = @patient)
    @service.update!(rules: @service.rules.merge("required_documents" => [ 1, 2 ]))
    @values.merge!(patient_id: person.id, patient_version: person.lock_version)
    @row = booked(accept: false)
  end

  def accept
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    @row.reload
  end

  def decide(allow)
    owner = Patients::OrderAccess.new(@b)
    owner.decide!(@row.id, type: 2, allow: allow, ticket: owner.review(@row.id)[:ticket])
  end

  def submit_end
    travel_to @at + 5.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload), feedback: "仅供双方核对的服务反馈") }
    @row.reload
  end

  def change_case(field)
    @row.with_lock do
      ((@row.details["complaints"] ||= {})["a"] ||= {})[field] = Time.current.iso8601(6)
      @row.save!
      Flow.recheck!(@row.id)
    end
    @row.reload
  end
end
