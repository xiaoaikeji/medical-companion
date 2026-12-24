module Appointments
  class Fulfillment
    STAFF = {
      "appointment.arrival_approved" => "核实到场通过", "appointment.arrival_rejected" => "要求补充签到",
      "appointment.arrival_viewed" => "核查签到凭据", "appointment.late_reviewed" => "登记迟到处理",
      "appointment.reached" => "联系上用户，恢复验证", "appointment.absent" => "失联未履约关单",
      "appointment.cancel_before_start" => "核实用户取消", "appointment.assisted" => "协助开始服务",
      "appointment.pass_review" => "用卡待核实", "appointment.start_blocked" => "开始冲突待核实"
    }.freeze
    ACTIONS = STAFF.merge(
      "appointment.checked_in" => "到场签到", "appointment.arrival_requested" => "异常签到待核实",
      "appointment.contact" => "登记联系结果", "appointment.absence_reported" => "上报用户失联",
      "appointment.started" => "验证开始服务", "appointment.code_paused" => "验码暂停十分钟",
      "appointment.code_read" => "下单人查看开工码"
    ).freeze
    CHECKS = {
      "assist" => %w[buyer worker arrival unavailable], "approve" => %w[arrival],
      "late" => %w[contact], "reached" => %w[arrival contact continue],
      "absent" => %w[arrival contact stopped unstarted], "cancel" => %w[buyer requested unstarted],
      "reject" => []
    }.freeze
    MISSING = { "location" => "定位", "photo" => "现场照片" }.freeze

    def self.archive!(order)
      data = order.details.delete("fulfillment")
      return if data.blank?
      raise Catalog::Error, "已经开始服务，请人工核实" if data["started_at"]
      order.details["arrival_history"] = order.details.fetch("arrival_history", []) +
        [ data.except("verification").merge("archived_at" => Time.current.iso8601(6)) ]
    end

    def self.worker(session, id, attempt:, version:, verifying: false)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |user, identity|
        scope = Order.where(id: Directory.id(id), taker_id: Taker.live.where(user_id: user.id).select(:id))
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) do |row|
          flow = new(row, user, version, verifying: verifying)
          raise Patients::Denied unless row.assignment["attempt_no"] == attempt && user.id == row.assignment["taker_user_id"] &&
            InvitationAccess.verified?(identity, flow.person)
          yield flow
        end
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError
      raise Catalog::Error, "安排正在更新，请刷新核对"
    end

    def self.check_in!(session, id, attempt:, version:, note:, location: nil, photo: nil, missing: [], reason: nil, place: nil)
      args = { attempt: attempt, version: version }
      if photo
        upload = worker(session, id, **args) { |flow| flow.photo_upload(photo) }
        blob = upload.create_blob!
      end
      worker(session, id, **args) { |flow| flow.submit!(note, location, blob, missing, reason, place) }
    rescue StandardError
      blob.purge if blob && !blob.attachments.exists?
      raise
    end

    def self.contact!(session, id, attempt:, version:, result:)
      worker(session, id, attempt: attempt, version: version) { |flow| flow.contact!(result) }
    end

    def self.report!(session, id, attempt:, version:)
      worker(session, id, attempt: attempt, version: version) { |flow| flow.report! }
    end

    def self.verify!(session, id, attempt:, version:, code:)
      result = worker(session, id, attempt: attempt, version: version, verifying: true) { |flow| flow.verify!(code) }
      raise result if result.is_a?(Catalog::Error)
      result
    end

    def self.code(session, id, version:, arrived:)
      raise Patients::Denied unless session.is_a?(Patients::Session) && arrived == true
      session.transaction do |buyer|
        scope = Order.where(user: buyer, id: Directory.id(id))
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) { |row| new(row, buyer, version, verifying: true).read_code }
      end
    end

    def self.staff(admin, id, version, late: false)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        scope = scope.where(id: Directory.id(id))
        raise ActiveRecord::RecordNotFound unless scope.exists?
        PaymentReceiver.locked(scope) { |row| yield new(row, actor, version, late: late) }
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError
      raise Catalog::Error, "安排正在更新，请刷新核对"
    end

    def self.handle!(admin, id, version:, operation:, note:, checks:, arrived_at: nil, contact_result: nil)
      staff(admin, id, version, late: operation == "late") do |flow|
        required = CHECKS[operation]
        raise Catalog::Error, "请逐项核实后再办理" unless required && checks.is_a?(Array) && (required - checks).empty?
        flow.handle!(operation, Change.note(note), arrived_at, contact_result)
      end
    end

    def self.evidence(admin, id, version:, photo:)
      staff(admin, id, version) { |flow| flow.evidence(photo) }
    end

    private_class_method :new, :worker, :staff
    attr_reader :person

    def initialize(order, actor, version, verifying: false, late: false)
      @order, @actor, @data = order, actor, order.fulfillment.deep_dup
      @fact = PatientOrders.facts(order)
      raise Patients::Denied unless @fact.eligible && (Change.before_start?(order) || (late && Change.handover?(order))) &&
        order.user.status == "active" && !order.patient.deleted_at
      # A batch of concurrent attempts may share a version. Only consecutive
      # wrong answers can extend this range. Any other write invalidates it.
      range = @data.dig("verification", "attempt_versions")
      shared = verifying && range && range.last == order.lock_version && version.is_a?(Integer) && version.between?(*range)
      stale! unless version == order.lock_version || shared
      @person = Taker.live.lock.find_by!(id: order.taker_id, user_id: @fact.taker_user_id, status: [ 1, 4 ])
      raise Patients::Denied unless User.lock("FOR SHARE NOWAIT").exists?(id: @person.user_id, status: "active")
      stale! if @data.any? && @data["scope"] != scope
    end

    def photo_upload(photo)
      submittable!
      ArrivalPhoto.new(photo, @order)
    end

    def submit!(note, location, blob, missing, reason, place)
      submittable!
      absent = []
      absent << "location" unless location
      absent << "photo" unless blob
      raise Catalog::Error, "请如实选择缺少的定位或现场照片" unless missing.is_a?(Array) && missing.size == absent.size && (absent - missing).empty?
      if location
        lat, lng = location.values_at(:lat, :lng) if location.is_a?(Hash)
        unless [ lat, lng ].all? { |x| x.is_a?(Integer) || x.is_a?(Float) } && lat.between?(-90, 90) && lng.between?(-180, 180)
          raise Catalog::Error, "请重新获取当前位置"
        end
      end
      Fulfillment.archive!(@order)
      @data = { "scope" => scope, "attempt_no" => @fact.attempt_no, "taker_id" => @person.id,
        "scheduled_at" => @order.scheduled_at.iso8601, "note" => Change.note(note), "missing" => missing }
      @data["location"] = { "lat" => lat, "lng" => lng } if location
      @data["photo_id"] = @order.arrival_photos_attachments.create!(blob: blob).id if blob
      now = Time.current.floor(6)
      @data["submitted_at"] = now.iso8601(6)
      if absent.any?
        @data.merge!("reason" => Change.note(reason), "place" => Change.note(place), "state" => "pending")
        save!("arrival_requested")
      else
        confirm!(now, now)
        save!("checked_in")
      end
    end

    def evidence(photo)
      stale! unless @data["state"].in?(%w[pending confirmed]) && !@data["started_at"]
      stale! unless @data[photo ? "photo_id" : "location"]
      result = photo ? ArrivalPhoto.read(@order) : @data.fetch("location").values_at("lat", "lng")
      audit!("arrival_viewed")
      result
    end

    def contact!(result)
      confirmed!
      stale! unless result.in?(%w[unreachable reached])
      @data["contacts"] = @data.fetch("contacts", []) + [ { "time" => stamp, "result" => result } ]
      save!("contact")
    end

    def report!
      confirmed!
      raise Catalog::Error, "请先联系本单联系人并登记结果" unless @data["contacts"]&.last&.dig("result") == "unreachable"
      raise Catalog::Error, "等待时间未到" if Time.current < Time.zone.iso8601(@data.fetch("report_at"))
      if @data["absence"]
        @data["absence_history"] = @data.fetch("absence_history", []) + [ @data["absence"] ]
      end
      @data["absence"] = { "state" => "reported", "at" => stamp }
      save!("absence_reported")
    end

    def read_code
      confirmed!
      value = StartCode.new(@order, @data).read
      audit!("code_read")
      value
    end

    def verify!(input)
      confirmed!
      result = StartCode.new(@order, @data).check(input)
      return start!("started") if result == :valid
      return result if result == :paused

      version = @order.lock_version
      range = @data["verification"]["attempt_versions"]
      first = range && range.last == version ? range.first : version
      @data["verification"]["attempt_versions"] = [ first, version + 1 ]
      persist!
      audit!("code_paused") if result == :locked
      result
    end

    def handle!(operation, note, arrived_at, contact_result)
      review = { "admin_id" => @actor.id, "at" => stamp, "note" => note, "checks" => CHECKS.fetch(operation) }
      case operation
      when "approve", "reject"
        stale! unless @data["state"] == "pending"
        @data["checkin_review"] = review
        if operation == "reject"
          @data["state"] = "rejected"
          save!("arrival_rejected", note)
        else
          now = Time.current.floor(6)
          submitted = Time.zone.iso8601(@data.fetch("submitted_at"))
          unless arrived_at.is_a?(Time) && arrived_at.between?(Time.zone.iso8601(@order.assignment["accepted_at"]), [ submitted, now ].min)
            raise Catalog::Error, "实际到场时间应在接单后，且不晚于本次签到提交时间"
          end
          confirm!(arrived_at, now)
          save!("arrival_approved", note)
        end
      when "late"
        stale! unless @data["late_minutes"].to_i.positive? && !@data["late_review"]
        @data["late_review"] = review.merge("contact" => Change.note(contact_result))
        save!("late_reviewed", note)
      when "reached", "absent"
        stale! unless reported?
        @data["absence"]["review"] = review
        @data["absence"]["state"] = operation
        if operation == "reached"
          @data["contacts"] << { "time" => stamp, "result" => "reached" }
          save!("reached", note)
        else
          cancel!("absent", note)
        end
      when "cancel"
        stale! if reported?
        @data["cancellation"] = review
        cancel!("cancel_before_start", note)
      when "assist"
        confirmed!
        @data["assistance"] = review
        start!("assisted", note)
      end
    end

    private

    def scope
      [ *@fact.assignment_key, @order.details.fetch("arrangement_revision", 0), @order.scheduled_at.iso8601(6), @order.area_id ]
    end

    def stamp = Time.current.iso8601(6)
    def stale! = raise(Catalog::Error, "订单或签到已变化，请刷新后重新核对")
    def reported? = @data.dig("absence", "state") == "reported"

    def submittable!
      stale! unless @order.status == "scheduled" && (@data.empty? || @data["state"] == "rejected")
    end

    def confirmed!
      stale! unless @data["state"] == "confirmed" && @data["verification"] && !reported?
    end

    def confirm!(arrival, now)
      minutes = Setting.lock("FOR SHARE").find_by!(key: "booking").settings.fetch("wait_minutes", 30)
      raise Catalog::Error, "请核对失联等待时长" unless minutes.is_a?(Integer) && minutes.between?(1, 2**31 - 1)
      scheduled = @order.scheduled_at
      @data.merge!("state" => "confirmed", "arrived_at" => arrival.iso8601(6), "checked_in_at" => now.iso8601(6),
        "late_minutes" => [ ((arrival - scheduled) / 60).ceil, 0 ].max, "wait_minutes" => minutes,
        "report_at" => ([ scheduled, arrival ].max + minutes.minutes).iso8601(6))
      StartCode.new(@order, @data).issue!
    end

    def start!(event, note = nil)
      checked = check_start(event)
      return checked unless checked.is_a?(Array)

      now, finish, entry = checked
      @data.except!("verification", "code_tag", "blocked", "pass_review")
      @data.merge!("state" => "started", "started_at" => now.iso8601(6), "expected_end_at" => finish.iso8601(6))
      @data["pass_entry_id"] = entry.id if entry
      if Change::OPEN.include?(@order.details.dig("change", "state"))
        @order.details["change"] = @order.details["change"].except("due").merge("state" => "kept")
      end
      @order.status = "in_service"
      save!(event, note)
      Marketing::Passes.use!(entry: entry, outcome: "confirmed", at: now, staff: { taker_id: @person.id }) if entry
      :started
    end

    # A correct answer ends the failure streak even when eligibility blocks
    # starting. Keep writes, redemption and audit failures outside this rescue.
    def check_start(event)
      StartCheck.new(@order, @person).call
    rescue StartCheck::PassReview => error
      @data.delete("assistance")
      @data["pass_review"] = error.message
      save!("pass_review", error.message)
      :pass_review
    rescue Matching::Conflict => error
      @data.delete("assistance")
      @data["blocked"] = error.message
      save!("start_blocked", error.message)
      :conflict
    rescue Catalog::Error => error
      raise unless event == "started"
      persist! if @data != @order.fulfillment
      error
    end

    def cancel!(event, note)
      Settlement.new(@order).verify_settled!(releasing: true)
      record!(event, note)
      @order.details["fulfillment"] = @data
      Fulfillment.archive!(@order)
      @order.details["arrangement_revision"] = @order.details.fetch("arrangement_revision", 0) + 1
      @order.details["materials"]&.merge!("authorized_documents" => [], "revisions" => {}, "assignment" => nil)
      @order.details["assignment"] = @order.assignment.except("accepted_scope", "handoff", "exit").merge("status" => "cancelled")
      if @order.details["change"]
        @order.details["change"] = @order.details["change"].except("due").merge("state" => "cancelled")
      end
      @order.assign_attributes(status: "cancelled", taker: nil)
      Redemption.cancel!(@order, event) { @order.save! }
      audit!(event)
      :cancelled
    end

    def record!(event, note)
      entry = { "action" => event, "at" => stamp, "actor_id" => @actor.id, "actor" => @actor.class.name,
        "attempt_no" => @fact.attempt_no, "note" => note }.compact
      @order.details["fulfillment_events"] = @order.details.fetch("fulfillment_events", []) + [ entry ]
    end

    def persist!
      @order.update!(details: @order.details.merge("fulfillment" => @data))
    end

    def save!(event, note = nil)
      record!(event, note)
      persist!
      audit!(event)
      @order.lock_version
    end

    def audit!(event)
      Log.record!(actor: @actor, category: "appointment", action: "appointment.#{event}", target: @order,
        source: @actor.is_a?(Admin) ? "admin" : "user", details: { order_no: @order.order_no,
          attempt_no: @fact.attempt_no, taker_id: @person.id, late_minutes: @data["late_minutes"] }.compact)
    end
  end
end
