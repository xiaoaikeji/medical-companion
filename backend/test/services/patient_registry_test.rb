require "test_helper"

class PatientRegistryTest < ActiveSupport::TestCase
  setup do
    @app = App.create!(provider: "wechat", status: "active", appid: "family", appsecret: SecureRandom.hex)
    @owner, @other = %w[山茶 松声].map { |name| User.create!(platform: "wechat", nickname: name) }
    @session = session(@owner)
    @registry = Patients::Registry.new(@session)
    @foreign = Patients::Registry.new(session(@other))
  end

  test "encrypted independent values, nulls and masks cannot escape through the read-only projection or logs" do
    result = @registry.create!(name_and_numbers)
    row = Patient.find(result[:id])
    assert_equal "TEST-DOC-1234X", row.id_number
    assert_equal "SAMPLE-CARD-9876", row.insurance_number
    assert_equal "••••234X", result[:documents][1]
    raw = Patient.connection.select_one("SELECT id_number, insurance_number FROM patients WHERE id = #{row.id}")
    raw.each_value { |s| assert_includes JSON.parse(s).keys, "p" }
    view = Patient.for_admin.find(row.id)
    assert view.has_id
    assert_raises(ActiveModel::MissingAttributeError) { view.insurance_number }
    [ raw, result, view.attributes, row.inspect, row.as_json, Log.where(target_type: "Patient").pluck(:details) ].each do |output|
      refute_match(/TEST-DOC|SAMPLE-CARD/i, output.to_s)
    end
    assert_raises(Patients::Denied) { @registry.reveal!(row.id, type: 1, proof: "unverified") }
    assert_raises(Patients::Denied) { @foreign.update!(row.id, version: 0, values: { name: "无权" }) }
    assert_empty @foreign.list
    assert_equal 1, Patient.count
    simple = @registry.create!({ name: "小圆", id_number: " ", insurance_number: "" })
    assert Patient.where(id: simple[:id], id_number: nil, insurance_number: nil).exists?
    assert @owner.business_history?
  end

  test "a plain value cannot bypass encryption through a bulk write" do
    assert_raises(ActiveRecord::StatementInvalid) do
      Patient.transaction(requires_new: true) do
        Patient.connection.execute("INSERT INTO patients(user_id,name,id_number,created_at,updated_at) VALUES (#{@owner.id},'测试','NOT-CIPHERTEXT',NOW(),NOW())")
      end
    end
  end

  test "same verified account across programs shares profiles, different accounts never do" do
    app = App.create!(provider: "wechat", status: "active", appid: "another")
    other_app = Patients::Registry.new(session(@owner, app))
    first = @registry.create!(name_and_numbers)
    assert_equal [ first ], other_app.list
    second = @foreign.create!(name_and_numbers)
    assert_not_equal second[:id], first[:id]
    assert_equal [ second ], @foreign.list
    assert_raises(Patients::Conflict) { @foreign.create!({ name: "甲", user_id: @owner.id }) }
    assert_raises(Patients::Denied) { Patients::Registry.new(@owner) }
    app.update!(status: "disabled")
    assert_raises(Patients::Denied) { other_app.list }
    @owner.update!(status: "disabled")
    assert_raises(Patients::Denied) { @registry.list }
  end

  test "same names need explicit confirmation but normalized identity duplicates are hard errors" do
    first = @registry.create!(name_and_numbers)
    other = { name: "小林 ", insurance_number: name_and_numbers[:insurance_number] }
    warning = assert_raises(Patients::Registry::Confirmation) { @registry.create!(other) }
    assert_equal [ first ], warning.choices
    second = @registry.create!(other, same_name: [ first[:id] ])
    assert_not_equal first[:id], second[:id]
    error = assert_raises(Patients::Conflict) do
      @registry.create!(other.merge(id_number: "TEST-DOC-1234X"), same_name: [ first[:id], second[:id] ])
    end
    assert_match(/已绑定/, error.message)
    assert_raises(Patients::Conflict) do
      @registry.update!(second[:id], version: 0, values: { id_number: "TEST-DOC-1234x " })
    end
    assert_raises(Patients::Conflict) { @registry.create!(other, same_name: [ first[:id] ]) }
    assert_equal 2, @registry.list.size
  end

  test "self replacement requires current confirmation and rolls back if auditing fails" do
    one = @registry.create!({ name: "小夏", relationship: "本人" })
    two = @registry.create!({ name: "夏青" })
    mark = ->(confirmed) { @registry.update!(two[:id], version: 0, values: { relationship: "本人" }, replace_self: confirmed) }
    assert_raises(Patients::Registry::Confirmation) { mark.call(nil) }
    assert_raises(Patients::Registry::Confirmation) { mark.call([ one[:id], 3 ]) }
    fail_edit = ->(log) { raise "audit failed" if log.action == "patient.edit" }
    begin
      Log.set_callback(:create, :before, fail_edit)
      assert_raises(RuntimeError) { mark.call([ one[:id], 0 ]) }
    ensure
      Log.skip_callback(:create, :before, fail_edit)
    end
    assert_equal [ one, two ], @registry.list
    mark.call([ one[:id], 0 ])
    assert_equal [ two[:id] ], Patient.active.where(relationship: "本人").pluck(:id)
    assert_raises(Patients::Conflict) { mark.call(nil) }
    assert_equal 1, Log.where(action: "patient.unmark").count
  end

  Dependencies = Struct.new(:flags) do
    def lock_dependencies!(patient:) = flags
  end

  test "deletion checks live dependencies, restoration rechecks limit, self and identity" do
    original = @registry.create!(name_and_numbers.merge(relationship: "本人"))
    args = { version: 0, reason: "duplicate" }
    assert_raises(Patients::Denied) { @registry.archive!(original[:id], **args) }
    source = Dependencies.new
    registry = Patients::Registry.new(@session, orders: source)
    assert_raises(Patients::Denied) { registry.archive!(original[:id], **args) }
    [ [ false, true ], [ true, false ] ].each do |flags|
      source.flags = flags
      assert_raises(Patients::Conflict) { registry.archive!(original[:id], **args) }
    end
    source.flags = [ false, false ]
    deleted = registry.archive!(original[:id], **args)
    assert_empty registry.list
    assert_equal [ deleted ], registry.list(archived: true)
    assert_raises(Patients::Denied) { registry.update!(deleted[:id], version: 1, values: { name: "乙" }) }
    assert_not Patient.find(deleted[:id]).destroy
    fresh = registry.create!({ name: "小林", relationship: "本人" })
    assert_nil fresh[:documents][1]
    assert_not_equal deleted[:id], fresh[:id]
    limit = Setting.create!(key: "booking", settings: { patient_limit: 1 })
    restore = -> { registry.restore!(deleted[:id], version: deleted[:version], reason: "needed") }
    assert_raises(Patients::Conflict) { restore.call }
    limit.update!(settings: { patient_limit: 4 })
    assert_raises(Patients::Registry::Confirmation) { restore.call }
    another = registry.create!(name_and_numbers.merge(name: "甲"))
    assert_match(/已绑定/, assert_raises(Patients::Conflict) { restore.call }.message)
    registry.archive!(another[:id], **args)
    registry.restore!(deleted[:id], version: 1, reason: "needed", replace_self: [ fresh[:id], 0 ])
    assert_equal original[:documents], registry.list.first[:documents]
    limit.update!(settings: { patient_limit: 1 })
    registry.update!(fresh[:id], version: 1, values: { relationship: "母亲" })
    assert_equal 2, registry.list.size
    assert_raises(Patients::Conflict) { registry.create!({ name: "另一个" }) }
  end

  test "birthday and contact are optional and document copies cannot be smuggled through profile" do
    profile = { emergency_contact: { name: "叶子", phone: "1234" }, languages: [ "普通话" ], mobility: "轮椅", care_needs: [ "陪同" ] }
    row = @registry.create!({ name: "陈晨", birthday: "1999-08-17", profile: profile })
    assert_equal 25, Patient.find(row[:id]).age_on(Date.new(2025, 8, 16))
    [ { birthday: "1990-02-31" }, { profile: { docs: 1 } }, { profile: { emergency_contact: {} } },
      { id_number: "TEST-COPY", profile: { care_needs: [ "TEST-COPY" ] } } ].each do |fields|
      assert_raises(Patients::Conflict) { @registry.create!(fields.merge(name: "测试")) }
    end
  end

  class Proof
    def consume!(identity:, patient:, type:, proof:)
      return false if @used || proof != [ identity.id, patient.id, type ]

      @used = true
    end
  end

  test "a verification is fresh and specific to the caller, document and profile" do
    row = @registry.create!(name_and_numbers)
    verified = Patients::Registry.new(@session, verification: Proof.new)
    proof = [ @owner.user_apps.first.id, row[:id], 1 ]
    assert_raises(Patients::Denied) { verified.reveal!(row[:id], type: 2, proof: proof) }
    assert_equal "TEST-DOC-1234X", verified.reveal!(row[:id], type: 1, proof: proof)
    assert_raises(Patients::Denied) { verified.reveal!(row[:id], type: 1, proof: proof) }
    disconnected = Patients::Registry.new(@session, orders: nil)
    assert_raises(Patients::Denied) { disconnected.update!(row[:id], version: 0, values: { id_number: "" }) }
    assert_equal row, @registry.list.first
    assert_equal 1, Log.where(action: "patient.read").count
  end

  test "nonempty archives protect rollback and account history even if no profiles remain active" do
    require Rails.root.join("db/migrate/20261223070000_create_patients")
    profile = Patient.create!(user: @owner, name: "归档", deleted_at: Time.current)
    assert @owner.business_history?
    assert_raises(ActiveRecord::IrreversibleMigration) { CreatePatients.new.down }
    assert Patient.archived.exists?(profile.id)
  end

  private

  def name_and_numbers
    { name: "小林", id_number: " TEST-DOC-1234x ", insurance_number: "SAMPLE-CARD-9876" }
  end

  def session(user, app = @app)
    binding = UserApp.create!(app: app, user: user, openid: "demo-#{user.id}")
    Patients::Session.new(app: app, token: MiniProgramSession.issue!(binding).fetch(:token))
  end
end
