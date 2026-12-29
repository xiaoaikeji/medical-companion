require_relative "appointment_setup"
require_relative "appointment_benefits"

module MiniProgramStaffOrders
  include AppointmentSetup
  include AppointmentBenefits

  def prepare_staff
    prepare_appointments
    @service.update!(rules: @service.rules.merge("required_documents" => []))
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 60))
    @program = @apps.last
    @desk = create_authorized_admin!(username: "staff_demo", role: "customer_service")
    @binding = UserApp.create!(app: @program, user: @worker, openid: SecureRandom.hex)
    @token = token_for(@binding)
    @buyer_headers = headers_for(token_for(UserApp.for_app(@apps.first).find_by!(user: @buyer)))
    @headers = switch(@token)
    @patient.update!(name: "样本甲")
  end

  def token_for(binding) = MiniProgramSession.issue!(binding).fetch(:token)
  def headers_for(token) = { "Authorization" => "Bearer #{token}" }

  def staff_path(action, app = @program) = "/api/apps/wechat/#{app.appid}/#{action}"

  def switch(token, action = "staff", app: @program)
    headers = headers_for(token)
    get staff_path("session/role", app), headers: headers
    assert_response :ok
    post staff_path("session/role/#{action}", app), headers: headers, as: :json, params: response.parsed_body.slice("role_version")
    assert_response :ok
    headers.merge("X-Role-Version" => response.parsed_body.fetch("role_version"))
  end

  def staff_booking(card: nil, direct: true, key: "appointment")
    intake = Appointments::Intake.new(@a)
    args = { key: key, values: @values.merge(at: @at, service_version: @service.lock_version,
      patient_version: @patient.lock_version, requested_taker_id: (direct ? @taker.id : nil), contact: { name: "样本乙", phone: "00000" }) }
    choice = card ? { choice: "card", card_id: card.id, bucket: "office" } : { choice: "coupon", coupon_id: voucher(@service.price).id }
    ticket = intake.preview(**args, **choice).ticket
    @row = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@a).cover!(@row.id, ticket: ticket)
    direct ? Appointments::Dispatch.direct!(@row.id) : manual_invite
    @row.reload
  end

  def manual_invite
    ticket = Appointments::Dispatch.candidates(@desk, @row.id, version: version).sole.ticket
    Appointments::Dispatch.invite!(@desk, @row.id, version: version, ticket: ticket)
    @row.reload
  end

  def version = @row.reload.lock_version
  def attempt = @row.assignment.fetch("attempt_no")
  def invitation = "staff/invitations/#{@row.order_no}/#{attempt}"
  def assignment = "staff/appointments/#{@row.order_no}/#{attempt}"

  def staff_request(action, body = nil, headers: @headers, app: @program, status: :ok)
    if body
      post staff_path(action, app), params: body, headers: headers, as: :json
    else
      get staff_path(action, app), headers: headers
    end
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    if status == :not_found
      assert_empty response.body
      return
    end
    refute_match(/SPECIMEN|TEST-ONLY|虚构隐私|ticket|identity_id|payment_no|taker_id|user_id|openid|role_version|snapshot|emergency_contact|audit|location_revision/, response.body)
    response.parsed_body
  end

  def accept_staff_order
    staff_request("#{invitation}/response", { version: version, decision: "accept" })
  end
end
