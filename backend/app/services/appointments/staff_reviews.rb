module Appointments
  # A completed service grants only a receipt and the two review operations.
  # Neither the original assignment nor the commission beneficiary proves
  # who finished the work. ReviewOrigin checks the round and handover trail.
  class StaffReviews
    class Mismatch < StandardError; end
    PAGE_SIZE = 20
    MAX_INTEGER = 9_007_199_254_740_991
    private_class_method :new

    def self.access(session, owner)
      raise Patients::Denied unless session.is_a?(MiniProgramRole::StaffSession)
      session.transaction do |user, proof|
        person = Taker.live.where(user_id: user.id, status: [ 1, 4 ]).lock("FOR SHARE NOWAIT").take!
        raise Patients::Denied unless user.id == owner && InvitationAccess.verified?(proof, person)
        yield new(session, person)
      end
    end

    def initialize(session, person)
      @session, @person = session, person
    end

    def page(before, received:)
      scope = orders.order(id: :desc)
      if received
        scope = scope.where(id: Review.where(direction: 1, taker: @person, worker_id: @person.user_id).select(:order_id))
      end
      # ReviewAppeal.received takes an update lock on the original. Avoid
      # upgrading shared locks held by two devices reading the same page.
      lock = received ? "FOR UPDATE NOWAIT" : "FOR SHARE NOWAIT"
      items = []
      while items.size <= PAGE_SIZE
        batch = before ? scope.where("orders.id < ?", before) : scope
        rows = batch.limit(PAGE_SIZE + 1).lock(lock).to_a
        rows.each do |order|
          next unless authorized?(order)
          item = reference(order).merge(id: order.id, service_name: order.item.fetch("name"),
            completed_at: order.completed_at.utc.iso8601(3))
          raise Mismatch unless integer?(item[:id], 1) && item[:service_name].is_a?(String) && item[:service_name].present?
          if received
            row = review(order, 1)
            next unless row && (row.public? || row.appeal)
            item.merge!(received_data(order, row))
          end
          items << item
          break if items.size > PAGE_SIZE
        end
        break if rows.size <= PAGE_SIZE
        before = rows.last.id
      end
      { items: items.first(PAGE_SIZE), next_before_id: (items[PAGE_SIZE - 1][:id] if items.size > PAGE_SIZE) }
    end

    def internal(number, attempt)
      order = original(number, attempt)
      internal_data(order, review(order, 2), Reviews.mine(@session, order.id, direction: 2))
    end

    def submit(number, body)
      order = original(number, body["attempt_no"])
      current = review(order, 2)
      digest = Checkout.fingerprint(body.fetch("key"))
      if current && current.current["key"] == digest
        raise Mismatch unless body["version"] <= order.lock_version && matches_submission?(current, digest, body)
      else
        raise Mismatch unless body["version"] == order.lock_version && body["review_version"] == (current&.version || 0)
        # A text correction must not silently drop an earlier attachment.
        if current
          raise Mismatch unless current.status == 2 && current.current["photos"].empty? &&
            current.control["history"].none? { |item| item["key"] == digest }
        end
      end
      result = Reviews.submit!(@session, order.id, direction: 2, key: body["key"], rating: body["rating"],
        content: body["content"], version: body["review_version"])
      row = review(order.reload, 2)
      raise Mismatch unless row && matches_submission?(row, digest, body)
      internal_data(order, row, result)
    end

    def received(number, attempt)
      order = original(number, attempt)
      row = review(order, 1) || raise(Patients::Denied)
      reference(order).merge(received_data(order, row))
    end

    def appeal(number, body)
      order = original(number, body["attempt_no"])
      row = review(order, 1) || raise(Patients::Denied)
      raise Patients::Denied unless row.id == body["review_id"]
      reason = Change.note(body["reason"])
      if row.appeal
        raise Mismatch unless body["version"] <= order.lock_version && matches_claim?(row, body, reason)
      else
        raise Mismatch unless order.lock_version == body["version"] && row.public? && row.version == body["review_version"]
      end
      result = ReviewAppeal.request!(@session, order.id, review_id: row.id, version: body["review_version"], reason: reason)
      row = review(order.reload, 1)
      raise Mismatch unless row && row.id == body["review_id"] && matches_claim?(row, body, reason)
      reference(order).merge(review_id: row.id, appeal: progress(row, result))
    end

    private

    # This SQL narrows candidates only. Authorization is repeated on the
    # locked original including verified final segments, before pagination.
    def orders
      Order.appointments.where(status: "completed").where.not(user_id: @person.user_id).where(<<~SQL.squish, person: @person.id, worker: @person.user_id.to_s)
        (taker_id = :person AND details #>> '{assignment,taker_user_id}' = :worker)
        OR (details #>> '{assignment,handover,segments,-1,taker_id}' = CAST(:person AS text)
          AND details #>> '{assignment,handover,segments,-1,user_id}' = :worker)
      SQL
    end

    def authorized?(order)
      ReviewOrigin.parties(order) == [ @person.id, @person.user_id ]
    rescue Patients::Denied
      false
    end

    def original(number, attempt)
      order = orders.lock("FOR UPDATE NOWAIT").find_by!(order_no: number)
      raise Patients::Denied unless authorized?(order) && order.assignment["attempt_no"] == attempt
      order
    end

    def integer?(value, minimum = 0) = value.is_a?(Integer) && value.between?(minimum, MAX_INTEGER)

    def reference(order)
      attempt = order.assignment["attempt_no"]
      raise Mismatch unless attempt.is_a?(String) && BusinessNumber::FORMAT.match?(attempt) &&
        BusinessNumber::FORMAT.match?(order.order_no) && integer?(order.lock_version)
      { number: order.order_no, attempt_no: attempt, version: order.lock_version }
    end

    def review(order, direction)
      row = Review.lock("FOR SHARE NOWAIT").find_by(order_id: order.id, direction: direction)
      control = order.details.dig("review_controls", direction.to_s)
      return if !row && control.nil?
      raise Patients::Denied unless row && row.taker_id == @person.id && row.worker_id == @person.user_id
      row.association(:order).target = order
      unless control.is_a?(Hash) && (history = control["history"]).is_a?(Array) && integer?(row.version, 1) &&
          history.size == row.version && history.each_with_index.all? { |entry, i| entry.is_a?(Hash) && entry["version"].eql?(i + 1) && entry["key"].is_a?(String) } &&
          history.pluck("key").uniq.size == history.size && control["edits"].in?([ 0, 1 ]) &&
          consistent_checks?(row) && row.valid? && integer?(row.id, 1)
        raise Mismatch
      end
      if control.key?("appeals")
        claims = control["appeals"]
        raise Mismatch unless claims.is_a?(Hash) && claims.size == 1 && row.appeal.is_a?(Hash) &&
          claims.keys == [ row.appeal["no"] ] && row.appeal["applicant_id"] == @person.user_id &&
          integer?(row.appeal["version"], 1) && row.appeal["version"] <= row.version
      end
      row
    end

    def consistent_checks?(row)
      photos, checks, result = row.current.values_at("photos", "checks", "result")
      return false unless photos.is_a?(Array) && checks.is_a?(Hash) &&
        photos.all? { |photo| photo.is_a?(Hash) && integer?(photo["id"], 1) } &&
        checks.values.all? { |state| state.in?(%w[pending pass reject]) }
      keys = photos.map { |photo| "photo:#{photo['id']}" }
      keys << "text" if row.content
      expected = checks.value?("reject") ? 2 : (checks.value?("pending") ? 0 : 1)
      keys.sort == checks.keys.sort && expected.eql?(result)
    end

    def matches_submission?(row, digest, body)
      row.version == body["review_version"] + 1 && row.current["key"] == digest && row.current["photos"].empty? &&
        row.rating == body["rating"] && row.read(row.content, "text") == body["content"]&.strip.presence
    end

    def internal_data(order, row, data)
      raise Mismatch unless data.is_a?(Hash)
      issues = data.fetch(:issues, [])
      unless data[:version] == (row&.version || 0) && data[:id] == row&.id && data[:status] == row&.label &&
          issues.is_a?(Array) && issues.all? { |issue| issue.is_a?(String) && issue.match?(/\A(?:文字|第 [1-9]\d* 张图片)\z/) }
        raise Mismatch
      end
      reference(order).merge(review_version: data[:version], status: data[:status], issues: issues)
    end

    def matches_claim?(row, body, reason)
      a = row.appeal
      a && a["version"] == body["review_version"] && a["attachment_ids"] == [] &&
        row.read(a["reason"], "appeal/#{a['no']}", a["version"]) == reason
    end

    def received_data(order, row)
      data = ReviewAppeal.received(@session, order.id)
      raise Mismatch unless data.is_a?(Hash) && data[:id] == row.id
      if row.public?
        raise Mismatch unless data.values_at(:version, :rating, :photos, :content).eql?(
          [ row.version, row.rating, row.current["photos"].pluck("id"), row.read(row.content, "text") ])
        visible = data.slice(:version, :rating, :content).merge(photo_count: data[:photos].size)
      end
      { review_id: row.id, review: visible, appeal: progress(row, data[:appeal]) }
    end

    def progress(row, data)
      return if !data && !row.appeal
      fields = %w[no version status submitted_at accepted_at closed_at attachment_ids]
      unless data.is_a?(Hash) && data["no"].is_a?(String) && BusinessNumber::FORMAT.match?(data["no"]) &&
          data.values_at(*fields).eql?(row.appeal&.values_at(*fields)) &&
          data["status"].in?(%w[pending processing closed]) && data["attachment_ids"].is_a?(Array)
        raise Mismatch
      end
      closed = data["status"] == "closed"
      accepted = data["status"] != "pending"
      if closed
        reply = row.read(row.appeal["reply"], "reply/#{data['no']}", row.appeal["decided_version"])
        raise Mismatch unless reply.is_a?(String) && reply.present? && data["reply"] == reply
      elsif !data["reply"].nil?
        raise Mismatch
      end
      { no: data["no"], version: data["version"], status: data["status"], photo_count: data["attachment_ids"].size,
        submitted_at: timestamp(data["submitted_at"]), accepted_at: timestamp(data["accepted_at"], accepted),
        closed_at: timestamp(data["closed_at"], closed), reply: data["reply"] }
    end

    def timestamp(value, required = true)
      return if !required && value.nil?
      raise Mismatch unless required && value.is_a?(String)
      Time.iso8601(value).utc.iso8601(3)
    end
  end
end
