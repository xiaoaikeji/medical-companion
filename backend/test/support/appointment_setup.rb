module AppointmentSetup
  def prepare_appointments
    @apps = %w[榕城陪诊 江南陪诊].map do |name|
      App.create!(provider: "wechat", status: "active", nickname: name, appid: "wx#{SecureRandom.hex(8)}")
    end
    @buyer, @other, @worker = %w[山茶 松声 秋月].map { |n| User.create!(platform: "wechat", nickname: n) }
    @a = appointment_session(@apps[0], @buyer)
    @b = appointment_session(@apps[1], @buyer)
    @c = appointment_session(@apps[0], @other)
    @patient = Patient.create!(user: @buyer, name: "王明华", phone: "13000008887", id_number: "SPECIMEN-X234", insurance_number: "TEST-ONLY-91")
    @same = Patient.create!(user: @buyer, name: @patient.name)
    @foreign = Patient.create!(user: @other, name: @patient.name)
    @area = Area.create!(src: SecureRandom.hex, src_id: 111, name: "西湖", fullname: "西湖区", enabled: true)
    @hospital = Hospital.create!(area: @area, name: "青松医院东院区", address: "春风路1号", enabled: true)
    @category = Category.create!(kind: "service", name: "陪同")
    @service = Service.create!(name: "陪同问诊", price: 18800, duration: 60, category: @category, location_type: "hospital",
      enabled: true, rules: { no_skill_required: true, requires_presence: true, required_documents: [ 1 ] })
    @settings = Setting.create!(key: "booking", settings: { max_days: 20, hospital_enabled: true, verify_mobile: false })
    @at = Date.tomorrow.in_time_zone.change(hour: 10)
    @taker = Taker.create!(area: @area, user: @worker, name: "林春风", nickname: "小林", phone: "13900000222", status: 1,
      profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "12:00" } ] } } })
    @values = { service_id: @service.id, patient_id: @patient.id, service_version: @service.lock_version,
      patient_version: @patient.lock_version, area_id: @area.id, hospital_id: @hospital.id, at: @at,
      contact: { name: "郑小秋", phone: "13000005555" } }
  end

  def appointment_session(app, user)
    identity = UserApp.create!(app: app, user: user, openid: SecureRandom.hex)
    Patients::Session.new(app: app, token: MiniProgramSession.issue!(identity)[:token])
  end

  def record(session = @a, key = "request1", **changes)
    intake = Appointments::Intake.new(session)
    values = @values.merge(changes)
    @tickets ||= {}
    ticket = @tickets[key] unless session == @c
    unless ticket || values[:accept_coordination]
      ticket = intake.preview(key: key, values: values).ticket
      @tickets[key] = ticket unless session == @c
    end
    intake.record!(key: key, values: values, ticket: ticket)
  end
end
