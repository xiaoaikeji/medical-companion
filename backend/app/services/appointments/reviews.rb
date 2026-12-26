module Appointments
  class Reviews
    ACTIONS = { "appointment.review_added" => "提交评价", "appointment.review_changed" => "更新评价",
      "appointment.review_checked" => "记录评价检测", "appointment.review_late" => "忽略过期评价检测",
      "appointment.review_hidden" => "隐藏隐私评价", "appointment.review_restored" => "恢复评价",
      "appointment.review_photo" => "核对评价图片", "appointment.review_low" => "登记差评提醒",
      "appointment.review_contact" => "记录差评联系", "appointment.review_finish" => "完成差评跟进",
      "appointment.review_appealed" => "提交评价申诉", "appointment.review_accept" => "受理评价申诉",
      "appointment.review_keep" => "申诉结案保留现状", "appointment.review_hide" => "申诉结案隐藏当前版",
      "appointment.review_evidence" => "核对申诉材料" }.freeze
    WARNING = "请勿上传患者姓名、病历、处方、证件或联系方式。"
    private_class_method :new

    def self.submit!(session, id, direction:, version:, key:, rating:, content: nil, photos: [], keep: [])
      blobs = []
      unless key.is_a?(String) && key.match?(/\A[\w-]{1,64}\z/) && photos.is_a?(Array) && keep.is_a?(Array) &&
          keep.uniq == keep && (content.nil? || content.is_a?(String)) && rating.is_a?(Integer) && rating.between?(1, 5)
        raise Catalog::Error, "请核对评价内容和星级"
      end
      digest = Checkout.fingerprint(key)
      prepare = lambda do |&work|
        ReviewOrigin.with_session(session, id, direction) do |row, actor|
          flow = new(row)
          next flow.summary if row.control&.fetch("history")&.any? { |item| item["key"] == digest }
          flow.check!(version)
          work.call(flow, actor)
        end
      end
      uploads = prepare.call { |flow, _| photos.map { |file| ReviewPhoto.new(file, flow.row.order, direction, digest) } }
      return uploads if uploads.is_a?(Hash)
      uploads.each { |upload| blobs << upload.create_blob! }
      prepare.call do |flow, actor|
        flow.submit!(actor, digest, rating, content&.strip.presence, keep, blobs)
        flow.summary
      end
    ensure
      blobs.each { |blob| blob.purge unless blob.attachments.exists? }
    end

    def self.mine(session, id, direction:)
      ReviewOrigin.with_session(session, id, direction) { |row, _| new(row).summary }
    end

    def self.photo(session, id, direction:, version:, attachment_id:)
      ReviewOrigin.with_session(session, id, direction) do |row, _|
        raise Patients::Denied unless direction == 1 && row.persisted? && version == row.version
        ReviewPhoto.read(row, row.current, attachment_id)
      end
    end

    def self.public_entries(taker_id)
      Review.published.includes(order: :user).where(taker_id: taker_id).order(id: :desc).filter_map do |row|
        next unless row.control && row.control["version"] == row.version && !row.control["hidden"] && row.current["result"] == 1
        { id: row.id, version: row.version, name: row.public_name, avatar: :generic, rating: row.rating,
          content: row.read(row.content, "text"), photos: row.current["photos"].map { |p| p["id"] } }
      end
    end

    def self.public_photo(id, version:, attachment_id:)
      Review.transaction do
        row = Review.published.lock("FOR SHARE").find_by!(id: id, version: version)
        ReviewPhoto.read(row, row.current, attachment_id)
      end
    rescue ActiveRecord::RecordNotFound
      raise Patients::Denied
    end

    def self.staff_photo(admin, id, review_id:, version:, attachment_id:)
      ReviewOrigin.with_staff(admin, id, review_id) do |row, actor|
        raise Patients::Denied unless version == row.version
        data = ReviewPhoto.read(row, row.current, attachment_id)
        audit!(row, actor, "photo")
        data
      end
    end

    def self.moderate!(admin, id, review_id:, version:, order_version:, step:, checked:, reason:)
      ReviewOrigin.with_staff(admin, id, review_id) do |row, actor|
        raise Catalog::Error, "评价已更新，请重新核实" unless version == row.version && order_version == row.order.lock_version
        raise Catalog::Error, "请核对隐私问题和本次处理依据" unless checked == "1"
        new(row).moderate!(actor, step, Change.note(reason))
      end
    end

    def self.audit!(row, actor, event, **details)
      Log.record!(actor: actor, source: actor.nil? ? "system" : (actor.is_a?(Admin) ? "admin" : "user"),
        category: "appointment", target: row.order, action: "appointment.review_#{event}",
        details: { order_no: row.order.order_no, review_id: row.id, direction: row.direction, version: row.version }.merge(details))
    end

    attr_reader :row

    def initialize(row)
      @row, @order, @now = row, row.order, Time.current.floor(6)
      @control = row.control || { "version" => 0, "history" => [], "edits" => 0 }
      @item = @control["history"].last
    end

    def check!(version)
      raise Catalog::Error, "评价已更新，请核对当前版本" unless @control["version"] == version
      unless @item
        if row.direction == 1
          due = Time.zone.iso8601(@order.fulfillment.fetch("review_due_at"))
          raise Catalog::Error, "已超过首次评价期限" unless @now < due
        end
        return
      end
      return if @item["result"] == 2
      raise Catalog::Error, "请等待本次检测结果" if @item["result"] == 0
      unless row.direction == 1 && @control["edits"].zero? && @control["edit_until"] && @now < Time.zone.iso8601(@control["edit_until"])
        raise Catalog::Error, "当前评价不可再修改"
      end
    rescue KeyError, ArgumentError
      raise Catalog::Error, "评价期限待核实"
    end

    def submit!(actor, key, rating, text, keep, blobs)
      kept = keep.map do |id|
        source = @item&.fetch("photos")&.find { |photo| photo["id"] == id }
        raise Patients::Denied unless source && @item["checks"]["photo:#{id}"] != "reject"
        source
      end
      first = @item.nil?
      @control["edits"] = 1 if @control["first_public_at"]
      @control["version"] += 1
      (@order.details["review_controls"] ||= {})[row.direction.to_s] = @control
      row.assign_attributes(version: @control["version"], rating: rating)
      row.content = text && row.seal(text, "text")
      @item = { "version" => row.version, "rating" => rating, "content" => row.content, "key" => key,
        "at" => @now.iso8601(6), "photos" => kept, "checks" => {}, "result" => 0 }
      @control["history"] << @item
      row.status = @control["hidden"] ? 3 : 0
      row.save! if first
      blobs.each { |blob| kept << { "id" => row.photos_attachments.create!(blob: blob).id, "key" => key } }
      @item["checks"]["text"] = "pending" if text
      kept.each { |photo| @item["checks"]["photo:#{photo['id']}"] = "pending" }
      save!(actor, first ? "added" : "changed")
    end

    def moderate!(actor, step, reason)
      case step
      when "hide"
        raise Catalog::Error, "请核对隐私问题" if row.status == 3 || (row.content.nil? && @item["photos"].empty?)
        @control["hidden"] = true
      when "restore"
        raise Catalog::Error, "须确认当前版本检测通过且隐私问题已解决" unless row.status == 3 && @item["result"] == 1
        @control.delete("hidden")
      else raise Patients::Denied
      end
      event = step == "hide" ? "hidden" : "restored"
      (@control["moderation"] ||= []) << { "action" => event, "actor_id" => actor.id, "version" => row.version,
        "at" => @now.iso8601(6), "reason" => row.seal(reason, "reason") }
      save!(actor, event)
    end

    def result!(version, part, outcome, reference)
      item = @control["history"].find { |v| v["version"] == version }
      raise Patients::Denied unless item && item["checks"].key?(part)
      return :replayed if item["checks"][part] != "pending"
      if version != row.version
        self.class.audit!(row, nil, "late", checked_version: version)
        return :late
      end
      @item["checks"][part] = outcome
      (@item["receipts"] ||= {})[part] = Checkout.fingerprint(reference)
      save!(nil, "checked")
      :recorded
    end

    def summary
      result = { version: @control["version"], warning: WARNING }
      result[:due_at] = @order.fulfillment["review_due_at"] if row.direction == 1
      return result unless @item
      issues = []
      issues << "文字" if @item["checks"]["text"] == "reject"
      ids = @item["photos"].map.with_index do |photo, index|
        issues << "第 #{index + 1} 张图片" if @item["checks"]["photo:#{photo['id']}"] == "reject"
        photo["id"]
      end
      return result.merge(id: row.id, status: row.label, issues: issues) if row.direction == 2
      result.merge(id: row.id, rating: row.rating, content: row.read(row.content, "text"), photos: ids, status: row.label,
        edit_until: @control["edit_until"], edits: @control["edits"], issues: issues,
        message: (issues.any? ? "请修改或替换未通过的内容后重新提交" : ("请等待检测结果" if row.status.zero?)))
    end

    private

    def save!(actor, event)
      checks = @item["checks"].values
      @item["result"] = checks.include?("reject") ? 2 : (checks.include?("pending") ? 0 : 1)
      row.status = @control["hidden"] ? 3 : @item["result"]
      if row.public? && !@control["first_public_at"]
        rules = ReviewRules.snapshot
        @control["first_public_at"] = @now.iso8601(6)
        @control["edit_until"] = (@now + rules["edit_hours"].hours).iso8601(6)
      end
      @item["published_at"] ||= @now.iso8601(6) if row.public?
      row.save!
      ReviewCases.sync!(row, @now)
      @order.save!
      self.class.audit!(row, actor, event, status: row.status)
    end
  end
end
