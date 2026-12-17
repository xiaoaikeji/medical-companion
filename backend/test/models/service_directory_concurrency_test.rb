require "test_helper"
require "timeout"

class ServiceDirectoryConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @one, @two = Array.new(2) { create_authorized_admin!(username: "editor_#{SecureRandom.hex(6)}", role: "operator") }
    @area = Area.create!(src: "fixture_#{SecureRandom.hex(3)}", src_id: 1, name: "测试区", fullname: "测试区", enabled: true)
    @previous = Setting.find_by(key: "booking")
    assert_nil @previous
  end

  teardown do
    Log.where(actor_id: [ @one.id, @two.id ], actor_type: "Admin", category: "settings").delete_all
    Setting.where(key: [ "admin_user_access:#{@one.id}", "admin_user_access:#{@two.id}" ]).delete_all
    Setting.where(key: "booking").delete_all unless @previous
    Admin.where(id: [ @one.id, @two.id ]).delete_all
    Area.where(id: @area.id).delete_all
    if @user
      UserApp.where(user_id: @user.id).delete_all
      User.where(id: @user.id).delete_all
      App.where(id: @app.id).delete_all
    end
  end

  test "W07 concurrent first writes share one row and retain both settings" do
    opener = change(@one, "hospital_enabled")
    chooser = change(@two, "default_area_id")
    race(-> { opener.setting("hospital_enabled", "1") }, -> { chooser.setting("default_area_id", @area.id.to_s) })
    assert_equal({ "default_area_id" => @area.id, "hospital_enabled" => true }, Setting.where(key: "booking").sole.settings)
  end

  test "W07 stale choice after close is rejected under the same lock" do
    closer = change(@one, "area", @area)
    chooser = change(@two, "default_area_id")
    race(-> { closer.area(@area.id, { enabled: false }) }, -> {
      assert_raises(Directory::Change::Conflict) { chooser.setting("default_area_id", @area.id.to_s) }
    })
    assert_nil Directory.booking.settings["default_area_id"]
    refute @area.reload.enabled?
  end

  test "W07 stale close after default changes requires explicit confirmation" do
    closer = change(@one, "area", @area)
    chooser = change(@two, "default_area_id")
    race(-> { chooser.setting("default_area_id", @area.id.to_s) }, -> {
      assert_raises(Directory::Change::Conflict) { closer.area(@area.id, { enabled: false }) }
    })
    assert_equal @area.id, Directory.booking.settings["default_area_id"]
    assert @area.reload.enabled?
  end

  test "W07 competing editors cannot lose updates" do
    first = change(@one, "area", @area)
    last = change(@two, "area", @area)
    race(-> { first.area(@area.id, { note: "先保存" }) }, -> {
      assert_raises(Directory::Change::Conflict) { last.area(@area.id, { note: "旧表单" }) }
    })
    assert_equal "先保存", @area.reload.note
    assert_equal 1, Directory::Change.history("area", @area).count
  end

  test "merged form commits different fields under contention without losing either" do
    first = Directory::SettingsForm.new(booking: Directory.booking, actor: @one)
    first.default_area_id = @area.id.to_s
    second = Directory::SettingsForm.new(booking: Directory.booking, actor: @two)
    second.hospital_enabled = "1"
    edits_a, edits_b = first.edits!, second.edits!
    race(-> { Directory::Change.new(actor: @one, revision: nil).settings(edits_a) }, -> {
      Directory::Change.new(actor: @two, revision: nil).settings(edits_b)
    })
    booking = Setting.where(key: "booking").sole
    assert_equal [ @area.id, true ], booking.settings.values_at("default_area_id", "hospital_enabled")
    assert_equal 1, Directory::Change.history("default_area_id", booking).count
    assert_equal 1, Directory::Change.history("hospital_enabled", booking).count
  end

  test "merged forms contending for one field check its version again after the lock" do
    booking = Setting.create!(key: "booking", settings: { hospital_enabled: true })
    edits = [ @one, @two ].map do |actor|
      form = Directory::SettingsForm.new(booking: booking, actor: actor)
      form.hospital_enabled = "0"
      form.edits!
    end
    race(-> { Directory::Change.new(actor: @one, revision: nil).settings(edits.first, confirm_close: true) }, -> {
      assert_raises(Directory::Change::Conflict) do
        Directory::Change.new(actor: @two, revision: nil).settings(edits.last, confirm_close: true)
      end
    })
    assert_equal false, booking.reload.settings["hospital_enabled"]
    assert_equal 1, Directory::Change.history("hospital_enabled", booking).count
  end

  test "I01 visit metadata and a concurrent selection are both preserved" do
    @app = App.create!(provider: "wechat", status: "active", appid: "visit_#{SecureRandom.hex(4)}")
    @user = User.create!(platform: "wechat", login_profile: { region: { city: "广州" } })
    ua = UserApp.create!(user: @user, app: @app, openid: "visit-fixture")
    key = MiniProgramSession.issue!(ua).fetch(:token)
    session = ActionDispatch::Integration::Session.new(Rails.application)
    race(-> { assert MiniProgramVisit.record(ua, { device_model: "样本" }, ip: nil) }, -> {
      session.patch "/api/apps/wechat/#{@app.appid}/area_selection", params: { area_id: @area.id },
        headers: { "Authorization" => "Bearer #{key}" }, as: :json
      assert_equal 200, session.response.status
    })
    assert_equal({ "region" => { "city" => "广州" }, "last_area_id" => @area.id, "device_model" => "样本" }, @user.reload.login_profile)
  end

  private

  def change(actor, kind, record = Directory.booking)
    Directory::Change.new(actor: actor, revision: Directory::Change.revision(kind, record, Directory.booking))
  end

  def race(first, second)
    ready = Queue.new
    db = ApplicationRecord.connection
    owner = db.select_value("SELECT pg_backend_pid()")
    job = nil
    ApplicationRecord.transaction do
      first.call
      job = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |conn|
          ready << conn.select_value("SELECT pg_backend_pid()")
          second.call
        end
      end
      Timeout.timeout(12) do
        contender = ready.pop
        assert_not_equal owner, contender
        ApplicationRecord.uncached do
          until db.select_value("SELECT #{owner} = ANY(pg_blocking_pids(#{contender}))")
            flunk("no lock: #{job.value.inspect}") unless job.alive?
            sleep 0.01
          end
          puts "#{name}: #{contender} waiting on #{owner}" if ENV["DIRECTORY_TRACE"]
        end
      end
    end
    job.value
  ensure
    job&.join(12)
  end
end
