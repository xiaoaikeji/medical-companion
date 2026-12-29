require "test_helper"
require "timeout"

class MiniProgramOnboardingConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    @actor = create_authorized_admin!(username: "apply_race", role: "operator")
    @buyer = User.create!(platform: "wechat")
    @area = Area.create!(src: "local", src_id: 101, name: "测试地区", fullname: "测试地区", enabled: true)
    @skill = Skill.create!(name: "测试技能", kind: 1, enabled: true, rules: Skill::CHECKS.keys.index_with { false })
    @apps = %w[甲 乙].map do |name|
      App.create!(provider: "wechat", status: "active", nickname: name, appid: "wx#{SecureRandom.hex(8)}")
    end
    @operations = Setting.create!(key: "operations")
    @booking = Setting.create!(key: "booking")
    @current = TakerAgreement.save!(@actor, revision: TakerAgreement.current(@actor)[:revision], enabled: true, text: "测试样本一")
  end

  teardown do
    Log.where(source: "admin", actor_type: "Admin", actor_id: @actor.id).delete_all
    Log.where(source: "user", actor_type: "User", actor_id: @buyer.id).delete_all
    TakerSkill.where(taker_id: Taker.where(user: @buyer)).delete_all
    Taker.where(user: @buyer).delete_all
    UserApp.where(user: @buyer).delete_all
    @operations.reload.taker_agreements_attachments.each(&:purge)
    [ @booking, @operations, @skill, @area, @buyer, *@apps ].each(&:delete)
    Setting.where(key: "admin_user_access:#{@actor.id}").delete_all
    @actor.delete
  end

  test "independent devices across apps serialize on the owner and create only one application" do
    first, second = @apps.map { |app| application(app) }
    assert_not_equal first.last[:revision], second.last[:revision]
    result = race(-> { assert_equal 201, submit(first) }) { submit(second) }
    assert_equal 409, result
    row = Taker.live.where(user: @buyer).sole
    assert_equal 0, row.status
    assert_equal 1, row.taker_skills.sole.history.size
    assert_equal 1, Log.where(action: "taker.apply", target_id: row.id).count
  end

  test "concurrent releases cannot overwrite a committed closure using an old revision" do
    draft = application(@apps.first)
    version = @current.fetch(:revision)
    result = race(-> { TakerAgreement.save!(@actor, revision: version, enabled: false) }) do
      begin
        TakerAgreement.save!(@actor, revision: version, enabled: true, text: "测试样本二")
      rescue Directory::Change::Conflict
        :stale
      end
    end
    assert_equal :stale, result
    assert_equal false, @booking.reload.settings.fetch("taker_apply")
    assert_equal 1, @operations.taker_agreements_attachments.count
    assert_equal 409, submit(draft)
    assert_empty Taker.where(user: @buyer)
  end

  private

  def application(app)
    binding = UserApp.create!(user: @buyer, app: app, openid: SecureRandom.hex)
    token = MiniProgramSession.issue!(binding).fetch(:token)
    path = "/api/apps/wechat/#{app.appid}/staff/application"
    headers = { "Authorization" => "Bearer #{token}" }
    get path + "/options", headers: headers
    assert_response :ok
    revision = response.parsed_body.fetch("revision")
    get "#{path}/agreement?revision=#{revision}", headers: headers
    assert_response :ok
    document = response.parsed_body
    [ path, headers, { revision: revision, confirmation: document.fetch("confirmation"), agree: true,
      agreement_version: document.fetch("version"), name: "虚构测试", phone: "00000000000", area_id: @area.id,
      area_ids: [], skills: [ { skill_id: @skill.id, photo_count: 0 } ] } ]
  end

  def submit(request_data)
    path, headers, input = request_data
    client = open_session
    client.post path, params: input, headers: headers, as: :json
    client.response.status
  end

  def race(first, &second)
    connection = ApplicationRecord.connection
    holder = connection.select_value("SELECT pg_backend_pid()")
    ready = Queue.new
    waiter = nil
    ApplicationRecord.transaction do
      first.call
      waiter = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |other|
          ready << other.select_value("SELECT pg_backend_pid()")
          second.call
        end
      end
      Timeout.timeout(10) do
        pid = ready.pop
        assert_not_equal holder, pid
        ApplicationRecord.uncached do
          until connection.select_value("SELECT #{holder} = ANY(pg_blocking_pids(#{pid}))")
            flunk("Expected the second operation to wait for the first transaction") unless waiter.alive?
            sleep 0.01
          end
        end
      end
    end
    waiter.value
  ensure
    waiter&.join(10)
  end
end
