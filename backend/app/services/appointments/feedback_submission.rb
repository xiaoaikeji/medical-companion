module Appointments
  # Both callers already hold the original order and active patient locks.
  # This verifies submission facts only. It never grants permission to read.
  class FeedbackSubmission < Data.define(:required, :submitted)
    class Inconsistent < StandardError; end

    def self.check!(order)
      data = order.fulfillment
      raise Inconsistent unless data.is_a?(Hash) && order.assignment.is_a?(Hash) && order.snapshot.is_a?(Hash) && order.scheduled_at
      raise Patients::Denied unless order.status.in?(%w[pending_completion completed]) && !order.supplement? &&
        !data["termination"] && data["completion_submitted_at"]
      Completion.verify_round!(order)
      verify_submission!(order, data)

      required = data.fetch("feedback_required")
      raise Inconsistent unless [ true, false ].include?(required) && order.snapshot.fetch("feedback_required", required) == required
      submitted = recorded?(order, data)
      raise Inconsistent if required && !submitted

      new(required: required, submitted: submitted)
    end

    def self.verify_submission!(order, data)
      ended = Time.iso8601(data.fetch("ended_at"))
      raise Inconsistent unless data["completion_submitted_at"] == data["ended_at"] && ended <= Time.current &&
        Time.iso8601(data.fetch("started_at")) <= ended
      if order.status == "completed"
        raise Inconsistent unless data["state"] == "completed" && data["completion_method"].in?(%w[confirmed auto_completed]) &&
          order.completed_at&.between?(ended, Time.current)
      else
        raise Inconsistent unless data["state"] == "submitted" && !data["completion_method"] && !order.completed_at
      end
      events = data.fetch("completion_events")
      raise Inconsistent unless events.is_a?(Array) && events.all?(Hash)
      submissions = events.select { |event| event["action"] == "submitted" }
      raise Inconsistent unless submissions.one? && submissions.first["actor"] == "User" &&
        submissions.first["actor_id"] == order.assignment.fetch("taker_user_id") &&
        Time.iso8601(submissions.first.fetch("at")).between?(ended, Time.current)
    end

    # Check the order's own links without downloading or decrypting either
    # kind of evidence. Never disclose the medium, count or storage keys.
    def self.recorded?(order, data)
      text = data["feedback"]
      ids = data.fetch("feedback_photo_ids")
      raise Inconsistent if data.key?("feedback") && !(text.is_a?(String) && text.present?)
      raise Inconsistent unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) && id.positive? } &&
        order.feedback_photos_attachments.pluck(:id).sort == ids.sort
      text.present? || ids.any?
    end
    private_class_method :verify_submission!, :recorded?
  end
end
