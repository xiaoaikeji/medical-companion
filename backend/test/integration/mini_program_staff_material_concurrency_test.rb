require "test_helper"
require "timeout"
require_relative "../support/mini_program_staff_orders"

class MiniProgramStaffMaterialConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include MiniProgramStaffOrders

  setup do
    prepare_staff
    @service.update!(rules: @service.rules.merge("required_documents" => [ 1, 2 ]))
    staff_booking
    accept_staff_order
    Appointments::Materials.confirm!(@desk, @row.id, version: version, required: [ 1, 2 ], to_view: [ 1, 2 ])
    @access = Patients::OrderAccess.new(@a)
    [ 1, 2 ].each do |type|
      @access.decide!(@row.id, type: type, allow: true, ticket: @access.review(@row.id)[:ticket])
    end
  end

  teardown do
    users = [ @buyer.id, @worker.id, @other.id ]
    Log.where(target_type: "Order", target_id: @row.id).delete_all
    Log.where(target_type: "Patient", target_id: @patient.id).delete_all
    MarketingEvent.where(user_id: users).delete_all
    offers = Coupon.where(user_id: users).pluck(:marketing_offer_id)
    Coupon.where(user_id: users).delete_all
    MarketingOffer.where(id: offers).delete_all
    Order.where(user_id: users).delete_all
    @taker.delete
    Patient.where(user_id: users).delete_all
    UserApp.where(user_id: users).delete_all
    User.where(id: users).delete_all
    @apps.each(&:delete)
    [ @service, @category, @hospital, @area, @settings ].each(&:delete)
    Setting.where(key: "admin_user_access:#{@desk.id}").delete_all
    @desk.delete
  end

  test "a waiting read sees the committed revocation and a preceding read is audited before withdrawal" do
    path = staff_path("#{assignment}/materials/read")
    body = { type: 1, version: version }
    first = @access.review(@row.id)[:ticket]
    result = compete(-> { @access.decide!(@row.id, type: 1, allow: false, ticket: first) }) do
      client = open_session
      client.post path, params: body, headers: @headers, as: :json
      [ client.response.status, client.response.parsed_body.key?("value") ]
    end
    assert_equal [ 409, false ], result
    assert_empty history("patient.read")
    assert_equal [ 2 ], @access.review(@row.id)[:authorized]

    second = @access.review(@row.id)[:ticket]
    compete(-> {
      post path, params: { type: 2, version: version }, headers: @headers, as: :json
      assert_response :ok
      assert response.parsed_body.key?("value")
    }) do
      @access.decide!(@row.id, type: 2, allow: false, ticket: second)
    end
    assert_equal [ "patient.revoke", "patient.read", "patient.revoke" ], history("patient.read", "patient.revoke")
    assert_empty @access.review(@row.id)[:authorized]
    post path, params: { type: 2, version: version }, headers: @headers, as: :json
    assert_response :not_found
    assert_empty response.body
    assert_equal 1, history("patient.read").size
  end

  private

  def history(*actions)
    Log.where(target_type: "Patient", target_id: @patient.id, action: actions).order(:id).pluck(:action)
  end

  def compete(first, &second)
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
