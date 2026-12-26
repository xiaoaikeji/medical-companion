module Appointments
  class Complaint
    ACTIONS = { "appointment.complaint_submitted" => "提交订单投诉", "appointment.complaint_reply" => "首次回应投诉",
      "appointment.complaint_progress" => "反馈投诉进展", "appointment.complaint_close" => "投诉结案",
      "appointment.complaint_withdrawn" => "下单人撤销投诉", "appointment.complaint_viewed" => "查看投诉图片",
      "appointment.complaint_downloaded" => "下载投诉图片" }.freeze

    def self.request!(session, id, version:, key:, type:, description:, photos: [], row_ids: nil)
      blobs = []
      unless key.is_a?(String) && key.match?(/\A[a-zA-Z0-9_-]{1,64}\z/) && photos.is_a?(Array)
        raise Catalog::Error, "请重新核对投诉申请"
      end
      digest = Checkout.fingerprint(key)
      prepared = owner(session, id) do |flow, _|
        previous = flow.replay(digest)
        next previous.progress if previous
        flow.check!(version, row_ids)
        raise Catalog::Error, "请选择投诉类型" unless ComplaintCase::TYPES.include?(type)
        raise Catalog::Error, "请填写投诉说明" if description.blank?
        Change.note(description)
        photos.map { |file| ComplaintPhoto.new(file, flow.order, digest) }
      end
      return prepared if prepared.is_a?(Hash)

      prepared.each { |upload| blobs << upload.create_blob! }
      attempts = 0
      begin
        owner(session, id) do |flow, identity|
          previous = flow.replay(digest)
          next previous.progress if previous
          ids = flow.check!(version, row_ids)
          flow.submit!(identity, digest, type, description, ids, blobs)
        end
      rescue ActiveRecord::RecordNotUnique => error
        attempts += 1
        raise unless error.message.include?("unique_appointment_complaint") && attempts < 5
        retry
      end
    ensure
      blobs.each { |blob| blob.purge unless blob.attachments.exists? }
    end

    def self.history(session, id)
      owner(session, id) { |flow| ComplaintCase.all(flow.order).map(&:progress) }
    end

    def self.withdraw!(session, id, no:, order_version:, version:)
      owner(session, id) do |flow|
        task = ComplaintCase.find!(flow.order, no)
        next task.progress if task.item["status"] == "withdrawn"
        task.verify!(order_version, version)
        task.withdraw!(flow.actor)
        flow.save!(task)
        task.progress
      end
    end

    def self.handle!(admin, id, no:, version:, order_version:, step:, **input)
      staff(admin, id) do |flow|
        task = ComplaintCase.find!(flow.order, no)
        task.verify!(order_version, version)
        task.handle!(flow.actor, step, **input)
        ComplaintLink.new(flow.order, flow.rows, task).link!(input[:refund_no]) if input[:refund_no].present?
        flow.save!(task)
      end
    end

    def self.photo(session, id, **input) = owner(session, id) { |flow| flow.photo(**input) }
    def self.staff_photo(admin, id, **input) = staff(admin, id) { |flow| flow.photo(**input) }

    def self.owner(session, id)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |buyer, identity|
        scope = Order.appointments.where(user_id: buyer.id, id: Directory.id(id))
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) { |row| yield new(row, buyer), identity }
      end
    end

    def self.staff(admin, id)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        scoped = scope.appointments.where(id: Directory.id(id))
        raise Patients::Denied unless scoped.exists?
        PaymentReceiver.locked(scoped) { |row| yield new(row, actor) }
      end
    end
    private_class_method :new, :owner, :staff

    attr_reader :actor, :order

    def initialize(order, actor)
      @order, @actor = order, actor
    end

    def rows
      @rows ||= [ order, *OvertimeLedger.new(order).rows ]
    end

    def photo(no:, attachment_id:, download: false)
      task = ComplaintCase.find!(order, no)
      task.history
      content = ComplaintPhoto.read(order, task.item, Directory.id(attachment_id))
      task.audit!(actor, download ? "downloaded" : "viewed")
      content
    end

    def replay(digest)
      ComplaintCase.all(order).find { |task| task.item["key"] == digest }
    end

    def check!(version, row_ids)
      raise Catalog::Error, "原单已更新，请刷新后核对" unless order.lock_version == version
      ids = row_ids.nil? ? [ order.id ] : row_ids
      raise Patients::Denied unless ids.is_a?(Array) && ids.any? && (ids - rows.map(&:id)).empty?
      rows.each do |row|
        next unless row == order || ids.include?(row.id)
        OvertimeRules.verify_segment!(order, row) if row.supplement?
        raise Catalog::Error, "请先核实历史投诉记录" unless row.details.fetch("complaints", {}).is_a?(Hash)
      end
      ids.uniq.sort
    end

    def submit!(identity, key, type, description, ids, blobs)
      now = Time.current.floor(6)
      no = 5.times.lazy.map { BusinessNumber.generate(now) }.find do |number|
        rows.none? { |row| row.details.fetch("complaints", {}).include?(number) }
      end
      raise Catalog::Error, "请重新提交投诉" unless no
      attachments = Order.no_touching { blobs.map { |blob| order.complaint_photos_attachments.create!(blob: blob).id } }
      item = ComplaintRules.snapshot(now).merge("no" => no, "type" => type, "submitted_at" => now.iso8601(6),
        "key" => key, "buyer_id" => actor.id, "identity_id" => identity.id, "row_ids" => ids, "attachment_ids" => attachments,
        "order_no" => order.order_no, "status" => "pending", "version" => 0, "events" => [])
      task = ComplaintCase.new(order, item)
      task.append!(actor, "submitted", item["submitted_at"], { "description" => Change.note(description) })
      (order.details["complaints"] ||= {})[no] = item
      refund = order.cancellation_request
      if refund && refund["status"] == "requested" && !refund["attempted"] && refund["decision"] == "auto_service"
        refund.merge!("decision" => "manual", "review_reason" => "exception")
        Cancellation.audit!(order, nil, "manual_refund")
      end
      save!(task)
      task.progress
    end

    def save!(task)
      item = task.item
      affected = rows.select { |r| item["row_ids"].include?(r.id) }
      raise Patients::Denied unless affected.map(&:id).sort == item["row_ids"]
      affected.each do |row|
        if row.supplement?
          OvertimeRules.verify_segment!(order, row)
          refs = row.details["complaints"] ||= {}
          if item["version"] > 1 && refs.dig(item["no"], "event_id") != item["event_id"]
            raise Catalog::Error, "请核对原单与加时投诉记录"
          end
          refs[item["no"]] = item.slice("no", "event_id", "status", "version", "submitted_at", "closed_at", "withdrawn_at")
        end
        if row.details.dig("commission", "status") == "pending"
          row.details["commission"]["status"] = "paused"
          CommissionSettlement.audit!(order, row, "held")
        end
        row.save! if row.supplement?
      end
      order.save!
      if order.status == "pending_completion"
        Completion.recheck!(order.id)
        order.reload
      end
    end
  end
end
