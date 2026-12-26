module Appointments
  class ReviewCases < Reviews
    STEPS = { "contact" => "记录联系", "finish" => "完成跟进", "accept" => "受理申诉",
      "keep" => "保留现状", "hide" => "隐藏并结案" }.freeze

    # One follow-up per review, with a single reminder receipt for each
    # qualifying version. Never infer contact or a resolution from a score.
    def self.sync!(row, now)
      control = row.control
      task = row.follow_up
      if row.status == 1
        thresholds = control["thresholds"] ||= {}
        thresholds[row.version.to_s] ||= ReviewRules.snapshot.fetch("low_stars")
        low = row.rating <= thresholds.fetch(row.version.to_s)
      end
      return unless task || low
      task ||= control["follow_up"] = { "status" => "pending", "submitted_at" => now.iso8601(6),
        "notified" => [], "events" => [] }
      task.merge!("active" => !!low, "version" => row.version, "rating" => row.rating, "visibility" => row.status)
      return unless low && !task["notified"].include?(row.version)
      task["notified"] << row.version
      audit!(row, nil, "low")
    end

    def self.pending(admin)
      Admins::UserAccess.with_order_handler(admin) do |scope, _|
        rows = Review.where(order_id: scope.appointments.select(:id))
        { follow_up: Review.following, appeal: Review.appealing }.flat_map do |kind, relation|
          rows.merge(relation).pluck(:id, :order_id, :direction, :version).map do |id, order, direction, version|
            { kind: kind, order_id: order, review_id: id, direction: direction, version: version }
          end
        end
      end
    end

    def self.handle!(admin, id, review_id:, version:, order_version:, step:, checked:, **input)
      ReviewOrigin.with_staff(admin, id, review_id) do |row, actor|
        unless version == row.version && order_version == row.order.lock_version
          raise Catalog::Error, "评价或办理进度有变化，请核对最新评价和办理记录"
        end
        raise Catalog::Error, "请先核对本单和处理依据" unless checked == "1"
        flow = new(row)
        case step
        when "contact", "finish" then flow.follow!(actor, step, input)
        when "accept", "keep", "hide" then flow.appeal!(actor, step, input)
        else raise Patients::Denied
        end
      end
    end

    def follow!(actor, step, input)
      task = row.follow_up
      raise Catalog::Error, "当前没有未结跟进" unless task && task["status"].in?(%w[pending processing])
      note = Change.note(input[:contact])
      result = Change.note(input[:result]) if step == "finish"
      at = @now.iso8601(6)
      task["events"] << { "step" => step, "at" => at, "version" => row.version, "actor_id" => actor.id,
        "contact" => row.seal(note, "contact"), "result" => (row.seal(result, "result") if result) }.compact
      task["status"] = result ? "closed" : "processing"
      task["closed_at"] = at if result
      task["operator_id"] = actor.id
      @order.save!
      self.class.audit!(row, actor, step)
    end

    def appeal!(actor, step, input)
      item = row.appeal
      unless item && item["no"] == input[:no] && item["version"] == input[:original_version] && row.appealed_version
        raise Patients::Denied
      end
      if step == "accept"
        raise Catalog::Error, "申诉已受理，请核对办理进度" unless item["status"] == "pending"
        item.merge!("status" => "processing", "accepted_at" => @now.iso8601(6), "accepted_by" => actor.id)
      else
        raise Catalog::Error, "请先核实受理情况" unless item["status"] == "processing"
        basis, reply = Change.note(input[:basis]), Change.note(input[:reply])
        if step == "hide"
          raise Catalog::Error, "请核实当前评价是否涉及隐私" unless input[:privacy] == "1"
        end
        item.merge!("status" => "closed", "decision" => step, "decided_version" => row.version,
          "closed_at" => @now.iso8601(6), "operator_id" => actor.id,
          "basis" => row.seal(basis, "basis/#{item['no']}"), "reply" => row.seal(reply, "reply/#{item['no']}"))
        moderate!(actor, "hide", basis) if step == "hide"
      end
      @order.save! if @order.changed?
      self.class.audit!(row, actor, step, appeal_no: item["no"], original_version: item["version"])
    end
  end
end
