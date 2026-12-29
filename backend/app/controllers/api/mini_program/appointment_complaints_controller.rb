module Api
  module MiniProgram
    class AppointmentComplaintsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Complaints = ::Appointments::Complaint
      Case = ::Appointments::ComplaintCase

      def create
        submit_complaint do |session, id, body|
          appointment_fields!(body, "key", "type", "description")
          key, type, description = body.values_at("key", "type", "description")
          raise InvalidAppointmentInput unless key.is_a?(String) && /\A[a-zA-Z0-9_-]{1,64}\z/.match?(key) &&
            Case::TYPES.include?(type) && description.is_a?(String) && description.present?

          note = ::Appointments::Change.note(description)
          progress = Complaints.request!(session, id, version: body["version"], key: key, type: type, description: note)
          # A matching key alone replays the service's previous result, even
          # for a different description, scope or attachment set.
          digest = ::Appointments::Checkout.fingerprint(key)
          complaint_result!(id, progress) do |item, cases|
            raise InvalidAppointmentResult unless item["key"] == digest && item["type"] == type &&
              progress["description"] == note && item["row_ids"] == [ id ] && item["attachment_ids"] == [] &&
              cases.values.one? { |entry| entry.is_a?(Hash) && entry["key"] == digest }
          end
        end
      end

      def withdraw
        submit_complaint do |session, id, body|
          appointment_fields!(body, "no", "complaint_version")
          no = body["no"]
          raise InvalidAppointmentInput unless appointment_number?(no) && appointment_integer?(body["complaint_version"], 1)

          progress = Complaints.withdraw!(session, id, no: no, order_version: body["version"], version: body["complaint_version"])
          complaint_result!(id, progress) do |item|
            raise InvalidAppointmentResult unless item["no"] == no && item["status"] == "withdrawn" && item["withdrawn_by"] == @user.id
          end
        end
      end

      private

      def submit_complaint(&block)
        submit_appointment(invalid: "invalid_complaint", unavailable: "complaint_unavailable", &block)
      end

      # Both actions can return a previous receipt. Verify it against the
      # still-locked original order, not the attempted request's versions.
      def complaint_result!(id, progress)
        raise InvalidAppointmentResult unless progress.is_a?(Hash) && appointment_number?(progress["no"])
        order = Order.appointments.where(user_id: @user.id).select(:id, :user_id, :order_no, :lock_version, :details).find(id)
        cases = order.details.fetch("complaints")
        raise InvalidAppointmentResult unless cases.is_a?(Hash)
        item = cases.fetch(progress["no"])
        raise InvalidAppointmentResult unless item.is_a?(Hash) && item["buyer_id"] == @user.id && item["order_no"] == order.order_no &&
          appointment_integer?(item["version"], 1) && Case::STATES.key?(item["status"]) && Case::TYPES.include?(item["type"]) &&
          progress["order_version"].eql?(order.lock_version) &&
          progress.slice("order_no", "no", "status", "version", "type").eql?(item.slice("order_no", "no", "status", "version", "type")) &&
          valid_history?(item)
        yield item, cases
        { version: order.lock_version, no: item["no"], complaint_version: item["version"], status: item["status"] }
      end

      def valid_history?(item)
        events = item["events"]
        return false unless events.is_a?(Array) && events.size == item["version"] && events.all? { |event| event.is_a?(Hash) }
        first, *steps = events.pluck("step")
        return false unless first == "submitted" && events.first["actor_id"] == @user.id
        case item["status"]
        when "closed" then return false unless steps.pop == "close"
        when "withdrawn" then return false unless steps.pop == "withdrawn" && events.last["actor_id"] == @user.id
        when "pending" then return steps.empty?
        when "processing" then return false if steps.empty?
        else return false
        end
        (steps - %w[reply progress]).empty?
      end
    end
  end
end
