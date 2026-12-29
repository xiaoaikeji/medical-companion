require "test_helper"
require "timeout"
require_relative "../support/appointment_setup"

class MiniProgramFavoriteConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include AppointmentSetup

  setup do
    prepare_appointments
    @tokens = @apps.map { |app| MiniProgramSession.issue!(UserApp.for_app(app).find_by!(user: @buyer))[:token] }
  end

  teardown do
    ids = [ @buyer.id, @other.id, @worker.id ]
    Favorite.where(user_id: ids).delete_all
    @taker.delete
    Patient.where(user_id: ids).delete_all
    UserApp.where(user_id: ids).delete_all
    User.where(id: ids).delete_all
    @apps.each(&:delete)
    [ @service, @category, @hospital, @area, @settings ].each(&:delete)
  end

  test "two app credentials for the same buyer serialize and each observes a single saved relation" do
    result = while_waiting(-> { assert_equal 200, save_person(0) })
    assert_equal 200, result
    assert_equal [ @taker.id ], Favorite.where(user: @buyer).pluck(:taker_id)
  end

  test "an in-flight favorite is rejected when the buyer loses access before acquiring the account lock" do
    result = while_waiting(-> { @buyer.lock! }) { @buyer.update!(status: "disabled") }
    assert_equal 403, result
    assert_empty Favorite.where(user: @buyer)
  end

  private

  def while_waiting(first)
    connection = ApplicationRecord.connection
    blocker = connection.select_value("SELECT pg_backend_pid()")
    ready = Queue.new
    waiter = nil
    ApplicationRecord.transaction do
      first.call
      waiter = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |other|
          ready << other.select_value("SELECT pg_backend_pid()")
          save_person(1)
        end
      end
      Timeout.timeout(10) do
        pid = ready.pop
        assert_not_equal blocker, pid
        ApplicationRecord.uncached do
          until connection.select_value("SELECT #{blocker} = ANY(pg_blocking_pids(#{pid}))")
            flunk("Second request did not wait") unless waiter.alive?
            sleep 0.01
          end
        end
      end
      yield if block_given?
    end
    waiter.value
  ensure
    waiter&.join(10)
  end

  def save_person(index)
    client = open_session
    client.post "/api/apps/wechat/#{@apps[index].appid}/people/#{@taker.id}/favorite",
      params: { area_id: @area.id, favorite: true }, headers: { "Authorization" => "Bearer #{@tokens[index]}" }, as: :json
    client.response.status
  end
end
