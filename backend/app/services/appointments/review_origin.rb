module Appointments
  # Completion and the accepted round establish the original worker. A
  # commission beneficiary or an unconfirmed request never names a successor.
  class ReviewOrigin
    def self.parties(order)
      data = order.fulfillment
      method = data["completion_method"]
      raise Patients::Denied unless order.status == "completed" && order.completed_at && !order.supplement? &&
        order.completed_at <= Time.current && data["state"] == "completed" && method.in?(%w[confirmed auto_completed partial])
      Completion.verify_round!(order)
      started, ended = %w[started_at ended_at].map { |key| Time.iso8601(data.fetch(key)) }
      events = data.fetch("completion_events")
      event = events.find { |e| e["action"] == method }
      worker = order.assignment["taker_user_id"]
      unless started < ended && ended <= order.completed_at && event && Time.iso8601(event.fetch("at")).between?(order.completed_at, Time.current) &&
          order.details.fetch("fulfillment_events").any? { |e| e["action"].in?(%w[started assisted]) && e["attempt_no"] == data["attempt_no"] }
        raise Patients::Denied
      end
      raise Patients::Denied unless worker.is_a?(Integer) && order.taker_id && order.assignment["invited_taker_id"] == order.taker_id
      if method == "partial"
        result = data.fetch("termination")
        raise Patients::Denied unless result["result"] == "partial" && result["evidence"].present? && event["actor_id"] == result["reviewer_id"]
      else
        raise Patients::Denied unless events.any? { |e| e["action"] == "submitted" && e["actor_id"] == worker } &&
          (method != "confirmed" || event["actor_id"] == order.user_id)
      end
      handover = order.assignment["handover"]
      return [ order.taker_id, worker ] if handover.nil? || (handover["status"] == "requested" && !handover.key?("segments"))

      # Only a verified, continuous record of actual service may replace
      # the initial worker. The manual coordination note alone cannot.
      segments = handover.fetch("segments")
      raise Patients::Denied unless handover["status"] == "verified" && handover["attempt_no"] == data["attempt_no"] &&
        handover["evidence"].present? && segments.is_a?(Array) && segments.any? &&
        segments.first.values_at("taker_id", "user_id") == [ order.taker_id, worker ] &&
        Log.where(target_type: "Order", target_id: order.id, source: "admin", status: "success", actor_type: "Admin", actor_id: handover.fetch("reviewer_id"),
          action: "appointment.handover", category: "appointment").where("details->>'segments_digest' = ?",
            Checkout.fingerprint(segments.map { |s| s.values_at("taker_id", "user_id", "started_at", "ended_at") }.to_json))
          .exists?(handover.fetch("event_id"))
      boundary = started
      segments.each do |segment|
        finish = Time.iso8601(segment.fetch("ended_at"))
        raise Patients::Denied unless Time.iso8601(segment.fetch("started_at")) == boundary && finish > boundary &&
          segment["user_id"].is_a?(Integer) && segment["user_id"] != order.user_id && segment["taker_id"].is_a?(Integer)
        boundary = finish
      end
      raise Patients::Denied unless boundary == ended && Taker.exists?(segments.last["taker_id"])
      segments.last.values_at("taker_id", "user_id")
    rescue KeyError, ArgumentError, TypeError, NoMethodError
      raise Patients::Denied
    end

    def self.with_session(session, id, direction)
      raise Patients::Denied unless session.is_a?(Patients::Session) && Review::DIRECTIONS.key?(direction)
      session.transaction do |user, identity|
        scope = Order.appointments.where(id: Directory.id(id))
        scope = scope.where(user: user) if direction == 1
        order = scope.lock.take!
        taker_id, worker_id = parties(order)
        if direction == 2
          raise Patients::Denied unless user.id == worker_id
          person = Taker.live.lock("FOR SHARE").find_by!(id: taker_id, user_id: worker_id, status: [ 1, 4 ])
          raise Patients::Denied unless InvitationAccess.verified?(identity, person)
        end
        row = Review.lock.find_or_initialize_by(order: order, direction: direction) do |record|
          record.taker_id, record.worker_id = taker_id, worker_id
        end
        row.association(:order).target = order
        raise Patients::Denied unless [ row.taker_id, row.worker_id ] == [ taker_id, worker_id ]
        yield row, user
      end
    end

    def self.with_staff(admin, id, review_id)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        order = scope.appointments.lock.find(Directory.id(id))
        row = Review.lock.find_by!(id: Directory.id(review_id), order: order)
        row.association(:order).target = order
        yield row, actor
      end
    end
  end
end
