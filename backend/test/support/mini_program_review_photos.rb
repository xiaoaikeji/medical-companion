require_relative "appointment_setup"
require_relative "appointment_benefits"
require_relative "appointment_arrival"

module MiniProgramReviewPhotos
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival

  def prepare_review
    travel_to Time.zone.local(2027, 1, 5, 8)
    prepare_appointments
    arrival_setup
    @channel = @apps.last
    binding = UserApp.for_app(@channel).find_by!(user: @worker)
    @token = MiniProgramSession.issue!(binding).fetch(:token)
    @staff_headers = { "Authorization" => "Bearer #{@token}" }
    get route("session/role"), headers: @staff_headers
    assert_response :ok
    post route("session/role/staff"), headers: @staff_headers, params: response.parsed_body.slice("role_version"), as: :json
    assert_response :ok
    role = response.parsed_body.fetch("role_version")
    @staff_headers["X-Role-Version"] = role
    @session = MiniProgramRole::StaffSession.new(app: @channel, token: @token, role_version: role)
    @buyer_headers = buyer_headers(@buyer)
    @row = booked
  end

  def complete_review_order
    travel_to @at + 10.minutes
    confirmed(@row)
    verify(@row, read_code(@row))
    travel_to @at + 5.hours
    Appointments::Completion.submit!(@session, @row.id, **current(@row.reload))
    Appointments::Completion.confirm!(@a, @row.id, version: version)
    @row.reload
  end

  def buyer_headers(user)
    binding = UserApp.for_app(@apps.first).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding).fetch(:token)}" }
  end

  def as_worker(*) = yield
  def route(path, app = @channel) = "/api/apps/wechat/#{app.appid}/#{path}"
  def buyer_path = "appointments/#{@row.order_no}/review/photos"
  def staff_path = "staff/completed_orders/#{@row.order_no}/review/photos"
  def appeal_path = "staff/reviews/#{@row.order_no}/appeal/photos"
  def version = @row.reload.lock_version
  def attempt = @row.assignment.fetch("attempt_no")
  def review(direction = 1) = Review.find_by!(order_id: @row.id, direction: direction)
  def jpg = fixture_file_upload("cover.jpg", "image/jpeg")
  def png = fixture_file_upload("storage.png", "image/png")

  def draft(key = "initial", count: 0, keep: [], uploads: 1, direction: 1)
    item = Review.find_by(order_id: @row.id, direction: direction)
    data = { version: version, review_version: item&.version || 0, key: key, rating: 4,
      photo_count: count, keep: keep, upload_count: uploads }
    direction == 1 ? data : data.merge(attempt_no: attempt)
  end

  def appeal(uploads = 1)
    { version: version, review_id: review.id, review_version: review.version,
      attempt_no: attempt, reason: "示例申请说明", upload_count: uploads }
  end

  def photo_request(path, data, files = [], status: :ok, staff: path.start_with?("staff/"), headers: nil, app: nil)
    url = route(path, app || (staff ? @channel : @apps.first))
    auth = headers || (staff ? @staff_headers : @buyer_headers)
    if files.empty?
      post url, headers: auth, params: data, as: :json
    else
      post url, headers: auth, params: { payload: data.to_json, photos: files }
    end
    checked_photos(status)
  end

  def correction(status: :ok, query: "attempt_no=#{attempt}")
    get route("#{staff_path}?#{query}"), headers: @staff_headers
    checked_photos(status)
  end

  def checked_photos(status)
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_no_match(/王明华|1300000|郑小秋|青松医院|内部记录|示例申请说明|proof.bin|storage.png|cover.jpg|patient|blob|user_id|openid|attachment|metadata|checksum|digest|role_version/, response.body)
    response.parsed_body unless response.body.empty?
  end

  def scan(direction, *outcomes)
    service = Appointments::ReviewDetection
    jobs = []
    client = Object.new
    client.define_singleton_method(:submit) { |**job| jobs << job }
    client.define_singleton_method(:verify) { |data| data }
    adapter = service.singleton_class
    original = adapter.instance_method(:adapter)
    adapter.define_method(:adapter) { client }
    assert_equal outcomes.size, service.dispatch(review(direction).id)
    jobs.zip(outcomes).each do |job, outcome|
      assert_equal :recorded, service.receive!(job.slice(:app_id, :ticket).merge(outcome: outcome, reference: "checked"))
    end
  ensure
    adapter.define_method(:adapter, original)
    adapter.send(:private, :adapter)
  end
end
