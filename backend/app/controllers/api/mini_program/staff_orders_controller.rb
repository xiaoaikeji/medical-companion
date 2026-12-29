module Api
  module MiniProgram
    class StaffOrdersController < BaseController
      include StaffOrderAccess
      wrap_parameters false

      Access = ::Appointments::InvitationAccess
      Dispatch = ::Appointments::Dispatch

      def invitations = collection(true)
      def appointments = collection(false)
      def invitation = single(true)
      def appointment = single(false)

      def answer
        staff_request do
          body = appointment_json!
          decision = body["decision"]
          case decision
          when "accept"
            appointment_fields!(body, "decision")
          when "decline"
            appointment_fields!(body, "decision", "reason")
            raise InvalidAppointmentInput unless Dispatch::DECLINES.key?(body["reason"])
          else
            raise InvalidAppointmentInput
          end
          authorized do
            row = target!
            result = Dispatch.respond!(@staff, id: row.id, attempt: @attempt, version: body["version"],
              answer: decision.to_sym, reason: body["reason"])
            verify_answer!(row.reload, result, body)
          end
        end
      end

      private

      def authorized
        @staff.transaction do |user, proof|
          raise Patients::Denied unless user.id == @user.id
          ActiveSupport::JSON.encode(yield proof)
        end
      end

      def collection(invited)
        staff_request do
          before = cursor!
          authorized do |proof|
            person = Taker.live.lock("FOR SHARE NOWAIT").find_by!(user_id: @user.id)
            raise Patients::Denied unless Access.verified?(proof, person)
            next { items: [], next_before_id: nil } if invited && person.status != 1
            page!(person, invited, before)
          end
        end
      end

      def single(invited)
        staff_request do
          raise InvalidAppointmentInput unless request.query_string.empty? && request.raw_post.to_s.empty?
          authorized do
            row = target!
            read_row(row.id, @number, @attempt, invited, detail: true)
          end
        end
      end

      def cursor!
        raise InvalidAppointmentInput unless request.raw_post.to_s.empty?
        return if request.query_string.empty?
        query = request.query_parameters
        if query.keys == [ "before_id" ] && !request.query_string.include?("&") && query["before_id"].is_a?(String)
          value = Directory.id(query["before_id"])
          return value if appointment_integer?(value, 1)
        end
        raise InvalidAppointmentInput
      end

      # Use only currently authorized rows to form a page. An expired invitation
      # may still be awaiting the background job which clears the assignment.
      def page!(person, invited, before)
        rounds = Order.appointments.where(taker_id: person.id).where.not(user_id: @user.id)
          .where(status: invited ? "pending_confirmation" : %w[pending_confirmation scheduled in_service])
          .where("details #>> '{assignment,status}' = ?", invited ? "invited" : "accepted").order(id: :desc)
        size = AccountPagination::PAGE_SIZE
        items = []
        cursor = before
        loop do
          batch = cursor ? rounds.where("id < ?", cursor) : rounds
          rows = batch.limit(size + 1).pluck(:id, :order_no, Arel.sql("details #>> '{assignment,attempt_no}'"))
          rows.each do |id, number, attempt|
            next unless appointment_number?(number) && appointment_number?(attempt)
            item = read_row(id, number, attempt, invited)
            return { items: items, next_before_id: before } if items.size == size
            items << item
            before = id
          rescue Patients::Denied, ActiveRecord::RecordNotFound
            next
          end
          break if rows.size <= size
          cursor = rows.last.first
        end
        { items: items, next_before_id: nil }
      end

      def read_row(id, number, attempt, invited, detail: false)
        data = invited ? Access.read(@staff, id: id, attempt: attempt) : Access.assigned(@staff, id: id, attempt: attempt)
        raise InvalidAppointmentResult unless data.is_a?(Hash) && data[:attempt_no] == attempt && appointment_integer?(data[:version]) &&
          staff_text?(data[:service]) && staff_text?(data[:area]) && (data[:hospital].nil? || staff_text?(data[:hospital]))
        summary = { number: number, attempt_no: attempt, version: data[:version], service: data[:service],
          start_at: appointment_time!(data[:start_at]), area: data[:area], hospital: data[:hospital] }
        if invited
          raise Patients::Denied unless data[:deadline].is_a?(Time) && data[:deadline] > Time.current
          raise InvalidAppointmentResult unless data[:patient].is_a?(String) && /\A\p{L}?＊＊\z/.match?(data[:patient])
          summary.merge(deadline: appointment_time!(data[:deadline]), patient: data[:patient], commission: estimate!(data[:commission]))
        else
          row = Order.appointments.find_by!(id: id, order_no: number, lock_version: data[:version])
          raise Patients::Denied unless row.assignment["attempt_no"] == attempt && row.assignment["taker_user_id"] == @user.id &&
            !row.fulfillment["ended_at"] && ::Appointments::PatientOrders.facts(row).eligible
          summary[:status] = row.status
          detail ? summary.merge(details!(row, data)) : summary
        end
      end

      def estimate!(value)
        return if value.nil?
        raise InvalidAppointmentResult unless value.is_a?(Hash) && appointment_integer?(value[:cents]) &&
          (value[:settle_days].nil? || appointment_integer?(value[:settle_days]))
        rate = value[:rate_bps]
        raise InvalidAppointmentResult unless (value[:mode] == "fixed" && rate.nil?) ||
          (value[:mode] == "rate" && appointment_integer?(rate) && rate <= 10_000)
        { cents: value[:cents], mode: value[:mode], rate_bps: rate, settle_days: value[:settle_days] }
      end

      def details!(row, data)
        contact = data[:contact]
        address = data[:address]
        raise InvalidAppointmentResult unless staff_text?(data[:patient]) && data[:patient] == row.snapshot.dig("patient", "name") &&
          contact.is_a?(Hash) && contact.keys.sort == %w[name phone] && contact.values.all? { |v| staff_text?(v) } &&
          contact == row.current_contact.slice("name", "phone") &&
          data[:remark] == row.latest_contact_change&.fetch("remark")&.presence &&
          (data[:remark].nil? || (staff_text?(data[:remark]) && data[:remark].size <= 300)) &&
          address == (row.details["address"] if row.location["type"] == "home")
        required = row.snapshot.fetch("feedback_required") { row.service.rules.fetch("feedback_required", false) }
        raise InvalidAppointmentResult unless [ true, false ].include?(required)
        result = { patient: data[:patient], contact: contact, address: address, arrival: arrival!(row),
          started_at: staff_time(row.fulfillment["started_at"]), feedback_required: required }
        result[:remark] = data[:remark] if data[:remark]
        result
      end

      def arrival!(row)
        data = row.fulfillment
        return if data.empty?
        ::Appointments::Completion.verify_round!(row)
        state = data.fetch("state")
        raise InvalidAppointmentResult unless %w[pending rejected confirmed started].include?(state) &&
          (data["late_minutes"].nil? || appointment_integer?(data["late_minutes"]))
        { state: state, arrived_at: staff_time(data["arrived_at"]), late_minutes: data["late_minutes"],
          report_at: staff_time(data["report_at"]), blocked: data["blocked"].present? || data["pass_review"].present? }
      end

      def verify_answer!(row, result, body)
        state = body["decision"] == "accept" ? "accepted" : "declined"
        data = row.assignment
        raise InvalidAppointmentResult unless result.is_a?(Hash) && result[:attempt] == @attempt && result[:result] == state &&
          row.order_no == @number && result[:version] == row.lock_version && appointment_integer?(row.lock_version, body["version"] + 1) &&
          data["status"] == state && data["attempt_no"] == @attempt && row.user_id != @user.id
        if state == "accepted"
          raise InvalidAppointmentResult unless ::Appointments::PatientOrders.facts(row).eligible && data["taker_user_id"] == @user.id
        else
          raise InvalidAppointmentResult unless !row.taker_id && !data["taker_user_id"] && data["reason"] == body["reason"] &&
            Taker.live.exists?(id: data["previous_taker_id"], user_id: @user.id)
        end
        { number: @number, attempt_no: @attempt, version: row.lock_version, result: state }
      end
    end
  end
end
