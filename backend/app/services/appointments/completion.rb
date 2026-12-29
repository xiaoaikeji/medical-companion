module Appointments
  class Completion
    include Termination
    include CompletionEffects
    private_class_method :new

    STAFF = { "appointment.interrupted" => "登记服务中断", "appointment.partial" => "核定部分履约",
      "appointment.not_started" => "更正误触开始", "appointment.extra_decided" => "核定分段金额" }.freeze
    ACTIONS = STAFF.merge("appointment.early_agreed" => "同意提前结束", "appointment.submitted" => "提交服务完成",
      "appointment.service_report_read" => "查看本单工作报告", "appointment.service_report_photo_read" => "查看本单工作报告附图",
      "appointment.feedback_read" => "查看获授权反馈", "appointment.completion_paused" => "暂停确认完成",
      "appointment.completion_resumed" => "恢复确认倒计时", "appointment.confirmed" => "下单人确认完成",
      "appointment.auto_completed" => "到期自动完成", "appointment.effects" => "复核完单权益").freeze

    def self.handle!(admin, id, version:, decision:, checks:, note:, **terms)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        scope = scope.appointments.where(id: id)
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) do |order|
          flow = new(order, actor)
          flow.check_version!(version)
          raise Catalog::Error, "请核实双方及实际履行情况" unless checks.is_a?(Array) && (%w[parties service] - checks).empty?
          reason = Change.note(note)
          case decision
          when "interrupt" then flow.interrupt!(reason)
          when "extra" then flow.segment!(reason, **terms)
          when "partial", "not_started" then flow.resolve!(decision, reason, **terms)
          else raise Catalog::Error, "请核实办理方式"
          end
        end
      end
    end

    def self.participant(session, id, version, attempt: nil, read: false)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |user, identity|
        scope = Order.appointments.where(id: Directory.id(id))
        scope = attempt ? scope.where(taker_id: Taker.live.where(user: user).select(:id)) : scope.where(user: user)
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) do |row|
          flow = new(row, user)
          flow.check_version!(version) unless read
          if attempt
            person = Taker.live.lock.find_by!(id: row.taker_id, user_id: user.id, status: [ 1, 4 ])
            raise Patients::Denied unless row.assignment["attempt_no"] == attempt && row.assignment["taker_user_id"] == user.id &&
              row.user.status == "active" && !row.patient.deleted_at && InvitationAccess.verified?(identity, person)
          end
          yield flow, identity
        end
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError
      raise Catalog::Error, "安排正在更新，请刷新"
    end
    private_class_method :participant

    def self.verify_round!(order)
      data = order.fulfillment
      fact = PatientOrders.facts(order)
      scope = PatientOrders.fulfillment_scope(order, fact)
      raise Patients::Denied unless order.assignment["status"] == "accepted" && fact.taker_user_id &&
        fact.taker_user_id != order.user_id && order.assignment["accepted_scope"] == fact.assignment_key &&
        data["scope"] == scope && data["attempt_no"] == fact.attempt_no && data["taker_id"] == order.taker_id
    end

    def self.submit!(session, id, attempt:, version:, feedback: nil, photos: [])
      submit_completion!(session, id, FeedbackPhoto, attempt: attempt, version: version, feedback: feedback, photos: photos)
    end

    # The staff endpoint accepts only work performed, handover notes, next
    # steps and dedicated service pictures. No client-supplied access flag.
    def self.submit_report!(session, id, attempt:, version:, feedback: nil, photos: [])
      raise Patients::Denied unless session.is_a?(MiniProgramRole::StaffSession)
      submit_completion!(session, id, ServiceReport, attempt: attempt, version: version, feedback: feedback, photos: photos)
    end

    def self.submit_completion!(session, id, media, attempt:, version:, feedback:, photos:)
      raise Patients::Denied unless attempt.present? && photos.is_a?(Array)
      blobs = []
      if photos.any?
        uploads = participant(session, id, version, attempt: attempt) do |flow|
          flow.active!
          photos.map { |file| media.new(file, flow.order) }
        end
        uploads.each { |upload| blobs << upload.create_blob! }
      end
      participant(session, id, version, attempt: attempt) { |flow| flow.submit!(feedback, blobs, media) }
    rescue StandardError
      blobs&.each { |blob| blob.purge unless blob.attachments.exists? }
      raise
    end

    private_class_method :submit_completion!

    def self.interrupt!(session, id, attempt:, version:, reason:)
      raise Patients::Denied unless attempt.present?
      participant(session, id, version, attempt: attempt) { |flow| flow.interrupt!(reason) }
    end

    def self.agree_early!(session, id, version:)
      participant(session, id, version) { |flow| flow.agree_early! }
    end

    def self.confirm!(session, id, version:)
      participant(session, id, version) { |flow| flow.confirm! }
    end

    def self.summary(session, id)
      participant(session, id, nil, read: true) { |flow| flow.summary }
    end

    # PaymentReceiver locks the active profile for this buyer. Limit that
    # lookup to its id, without loading the profile or any document fields.
    def self.feedback(session, id, version:, photo: nil)
      raise Patients::Denied if session.is_a?(MiniProgramRole::StaffSession) || !version.is_a?(Integer) || version.negative?
      result = Patient.active.select(:id).scoping do
        participant(session, id, version) { |flow, identity| FeedbackPhoto.read(flow, identity, photo: photo) }
      end
      result || raise(Patients::Denied)
    end

    def self.service_report(session, id, version:, position: nil)
      raise Patients::Denied unless session.is_a?(MiniProgramRole::BuyerSession) && version.is_a?(Integer) && version >= 0
      result = Patient.active.select(:id).scoping do
        participant(session, id, version) do |flow, identity|
          ServiceReport.for_buyer(flow, identity, position: position)
        end
      end
      result || raise(Patients::Denied)
    end

    # Case writers call this inside the same transaction after saving the
    # associated case. The periodic worker uses the identical locked path.
    def self.recheck!(id, automatic: false, review_only: false)
      PaymentReceiver.locked(Order.appointments.where(id: id)) do |order|
        flow = new(order)
        if order.status == "completed"
          flow.revisit!(review_only: review_only)
        elsif order.status == "pending_completion"
          automatic ? flow.confirm! : flow.sync!
        end
      end
    end

    def self.run
      failures = []
      Order.appointments.where("status = 'pending_completion' OR (status = 'completed' AND details->>'completion_retry' = 'true')")
        .find_each do |row|
        recheck!(row.id, automatic: true)
      rescue StandardError => error
        Rails.logger.warn("Completion deferred (order #{row.id}, #{error.class.name})")
        failures << row.id
      end
      failures
    end

    attr_reader :order, :ledger

    def initialize(order, actor = nil)
      @order, @actor, @data = order, actor, order.fulfillment
      @ledger = OvertimeLedger.new(order)
      @clock = CompletionClock.new(order, @ledger.rows)
    end

    def check_version!(version)
      raise Catalog::Error, "原单已变化，请刷新" unless version == order.lock_version
    end

    def active!
      raise Catalog::Error, "请核实服务状态" unless order.status == "in_service" && @data["state"] == "started" &&
        !@data["ended_at"] && @data["started_at"] && Time.zone.iso8601(@data["started_at"]) <= Time.current
      self.class.verify_round!(order)
    end

    def agree_early!
      active!
      raise Catalog::Error, "已到约定结束时间" unless Time.current < ledger.expected_end
      raise Catalog::Error, "请先核实原安排" if order.assignment.dig("handover", "status") == "manual"
      @data["early_agreement"] = { "buyer_id" => @actor.id, "at" => Time.current.iso8601(6),
        "expected_end" => ledger.expected_end.iso8601(6), "scope" => @data["scope"] }
      record!("early_agreed")
    end

    def submit!(feedback, blobs, media)
      active!
      raise Catalog::Error, "交接安排待客服核实" if order.assignment.dig("handover", "status") == "manual"
      raise Catalog::Error, "请核实反馈内容" unless feedback.nil? || feedback.is_a?(String)
      text = feedback&.strip.presence
      text = nil unless text&.match?(/[^\p{Space}\p{Cf}\p{Cc}]/)
      required = order.snapshot.fetch("feedback_required") do
        Service.lock("FOR SHARE").find(order.service_id).rules.fetch("feedback_required", false)
      end
      raise Catalog::Error, "请填写服务反馈或上传反馈图片" if required && !text && blobs.empty?
      agreement = @data["early_agreement"]
      if Time.current < ledger.expected_end && !(agreement && agreement["buyer_id"] == order.user_id &&
          agreement["scope"] == @data["scope"] && agreement["expected_end"] == ledger.expected_end.iso8601(6))
        raise Catalog::Error, "提前做完请先取得下单人同意，确实无法继续请登记中断"
      end
      @data["feedback"] = media.seal_text(order, text) if text
      @data["feedback_photo_ids"] = blobs.map { |blob| order.feedback_photos_attachments.create!(blob: blob).id }
      now = Time.current.floor(6)
      @data.merge!("completion_submitted_at" => now.iso8601(6), "reminder" => "pending", "feedback_required" => required)
      ServiceReport.mark!(self) if media == ServiceReport && (text || blobs.any?)
      @clock.start!(now)
      stop!(now, "submitted")
    end

    def interrupt!(reason)
      active!
      now = Time.current.floor(6)
      @data["termination"] = { "reason" => Change.note(reason), "at" => now.iso8601(6),
        "actor_type" => @actor.class.name, "actor_id" => @actor.id }
      stop!(now, "interrupted")
    end

    def sync!
      event = @clock.sync!(Time.current.floor(6))
      record!(event) if event
    end

    def confirm!
      return :closed unless order.status == "pending_completion"
      sync!
      return :blocked if @clock.blockers.any? || !@data["completion_due_at"] || !@data["completion_submitted_at"]
      now = Time.current.floor(6)
      return :waiting unless @actor || now >= Time.zone.iso8601(@data["completion_due_at"])
      finalize!(@actor ? "confirmed" : "auto_completed", now)
    end

    def finalize!(event, now)
      self.class.verify_round!(order)
      raise Catalog::Error, "请先核实未结事项" unless order.status == "pending_completion" &&
        @data["ended_at"] && @clock.blockers.empty?
      Settlement.new(order).verify_settled!(redeemed: true)
      days = Setting.lock("FOR SHARE").find_by(key: "reviews")&.settings&.fetch("submit_days", 15) || 15
      raise Catalog::Error, "请核实评价期限" unless days.is_a?(Integer) && days.positive?
      @data.except!("completion_due_at", "completion_remaining_seconds", "completion_blocks", "reminder")
      @data.merge!("state" => "completed", "completion_method" => event, "review_due_at" => (now + days.days).iso8601(6))
      finish!(now)
      @data = order.fulfillment
      record!(event)
      :completed
    end

    def revisit!(review_only: false)
      return unless @data["completion_method"]
      refresh!(review_only: review_only)
      record!("effects") if order.changed?
    end

    def summary
      partial = @data.dig("termination", "result") == "partial"
      { version: order.lock_version, state: order.status, label: partial ? "提前结束，已处理" : Order::STATES.fetch(order.status),
        ended_at: @data["ended_at"], due_at: @data["completion_due_at"], completed_at: order.completed_at,
        review_due_at: @data["review_due_at"], after_sales: order.status == "completed",
        paused: @data["completion_blocks"].present? }
    end

    def record!(event)
      item = { "action" => event, "at" => Time.current.iso8601(6), "actor" => @actor&.class&.name, "actor_id" => @actor&.id,
        "blocks" => @data["completion_blocks"] }.compact
      (@data["completion_events"] ||= []) << item
      order.save!
      @data = order.fulfillment
      @clock = CompletionClock.new(order, ledger.rows)
      log = audit!(event)
      InvitationNotice.enqueue(log) if event.in?(%w[submitted confirmed auto_completed partial])
      order.lock_version
    end

    def audit!(event)
      Log.record!(actor: @actor, source: @actor ? (@actor.is_a?(Admin) ? "admin" : "user") : "system",
        category: "appointment", action: "appointment.#{event}", target: order, details: { order_no: order.order_no })
    end

    private

    def stop!(now, event)
      ledger.rows.select { |row| row.status == "in_service" }.each do |row|
        elapsed = now - Time.zone.iso8601(row.fulfillment.fetch("started_at"))
        raise Catalog::Error, "请核实加时实际起点" if elapsed.negative?
        row.update!(status: "pending_completion", details: row.details.merge("partial" => elapsed < row.details.fetch("extra_minutes").minutes,
          "fulfillment" => row.fulfillment.merge("ended_at" => now.iso8601(6))))
        Overtime.record!(order, "extra_ended", actor: @actor, row: row)
        @data = order.fulfillment
        @clock = CompletionClock.new(order, ledger.rows)
      end
      @data.merge!("state" => event, "ended_at" => now.iso8601(6))
      order.details["materials"]&.merge!("authorized_documents" => [], "revisions" => {}, "assignment" => nil)
      order.details.delete("overtime_offer")
      order.status = "pending_completion"
      record!(event)
      sync!
      order.lock_version
    end
  end
end
