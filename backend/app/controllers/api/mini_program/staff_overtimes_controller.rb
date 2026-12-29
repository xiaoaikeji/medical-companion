module Api
  module MiniProgram
    class StaffOvertimesController < BaseController
      include StaffOrderAccess
      wrap_parameters false

      Rules = ::Appointments::OvertimeRules
      PLAN = %w[minutes unit_minutes unit_cents units payable start_at end_at].freeze

      def show = handle(:read)
      def preview = handle(:preview)
      def proposal = handle(:proposal)
      def response_to_offer = handle(:response)
      def enter = handle(:enter)
      def finish = handle(:finish)

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :confirmation, :ticket ])
        super
      end

      def handle(step)
        staff_request do
          @input = input!(step)
          @flow = ::Appointments::Overtime.new(@staff)
          result = @staff.transaction do |user, _proof|
            raise Patients::Denied unless user.id == @user.id
            # Keep the same lock order as Overtime. Its session and worker
            # checks still run for every read, quote and write.
            scope = Order.appointments.where(id: target!.id, order_no: @number)
            ::Appointments::PaymentReceiver.locked(scope) do |parent|
              @parent = parent
              verify_round!
              raise InvalidAppointmentResult unless step == :read || parent.lock_version == @input["version"]
              ActiveSupport::JSON.encode(dispatch_step(step).merge(number: @number, attempt_no: @attempt))
            rescue Rules::ExistingConflict => error
              # Preserve only the original service's handoff to support.
              raise InvalidAppointmentResult unless parent.reload.details["overtime_problem"] == error.message
              :review
            end
          end
          return render_error(:conflict, "overtime_review", "原服务安排需客服核实") if result == :review
          result
        end
      end

      def verify_round!
        raise Patients::Denied unless @parent.status == "in_service" && @parent.user_id != @user.id &&
          @parent.assignment["taker_user_id"] == @user.id && @parent.assignment["attempt_no"] == @attempt &&
          @parent.fulfillment["state"] == "started" && !@parent.fulfillment["ended_at"]
        ::Appointments::Completion.verify_round!(@parent)
      end

      def input!(step)
        if step == :read
          raise InvalidAppointmentInput unless request.query_string.empty? && request.raw_post.to_s.empty? && request.request_parameters.empty?
          return
        end

        body = appointment_json!
        if step.in?([ :enter, :finish ])
          @segment = request.path_parameters[:segment_number]
          raise Patients::Denied unless appointment_number?(@segment)
          appointment_fields!(body, "segment_version")
          raise InvalidAppointmentInput unless appointment_integer?(body["segment_version"])
        else
          fields = [ "minutes" ]
          fields += %w[payable confirmation] unless step == :preview
          fields << "decision" if step == :response
          appointment_fields!(body, *fields)
          raise InvalidAppointmentInput unless quantity?(body["minutes"])
          if step != :preview
            raise InvalidAppointmentInput unless quantity?(body["payable"]) && body["confirmation"].is_a?(String) &&
              /\A[0-9a-f]{64}\z/.match?(body["confirmation"])
          end
          raise InvalidAppointmentInput if step == :response && !%w[agree decline].include?(body["decision"])
        end
        body
      end

      def quantity?(value) = value.is_a?(Integer) && value.between?(1, 2_147_483_647)

      def dispatch_step(step)
        current = progress!
        return current if step == :read
        return change_segment!(step, current) if @segment
        if step == :response
          confirm!(current)
          agree = @input["decision"] == "agree"
          raise InvalidAppointmentResult if agree && (current[:from] != "buyer" || current[:approved])
          revision = agree ? @flow.agree!(@parent.id, version: current[:version]) : @flow.decline!(@parent.id, version: current[:version])
          return changed!(current, revision, agree ? current[:plan] : nil, agree ? "buyer" : nil, agree)
        end

        raise InvalidAppointmentResult if current[:plan]
        minutes = @input["minutes"]
        raw = @flow.preview(@parent.id, version: current[:version], minutes: minutes)
        ticket = raw.fetch("ticket")
        raise InvalidAppointmentResult unless staff_text?(ticket)
        plan = plan!(raw, current[:expected_end])
        quote = { version: current[:version], plan: plan, confirmation: confirmation("preview", ticket) }
        return quote if step == :preview

        confirm!(quote)
        revision = @flow.propose!(@parent.id, version: current[:version], minutes: minutes, ticket: ticket)
        changed!(current, revision, plan, "worker", false)
      end

      def confirmation(stage, evidence)
        ::Appointments::Checkout.fingerprint([ "staff-overtime", stage, @app.id, @identity.id, @user.id, role_version,
          @parent.id, @parent.order_no, @attempt, @parent.lock_version, evidence ].to_json)
      end

      def confirm!(current)
        raise InvalidAppointmentResult unless current[:plan] && current[:plan].values_at("minutes", "payable") == @input.values_at("minutes", "payable") &&
          ActiveSupport::SecurityUtils.secure_compare(current[:confirmation], @input["confirmation"])
      end

      def progress!
        offer = @parent.details["overtime_offer"]
        raise InvalidAppointmentResult unless offer.nil? || (offer.is_a?(Hash) && offer["plan"].is_a?(Hash))
        state = @flow.read(@parent.id)
        version = state.fetch(:version)
        raise InvalidAppointmentResult unless appointment_integer?(version) && version == @parent.lock_version
        expected = appointment_time!(state.fetch(:expected_end))
        from, approved, plan = state.values_at(:from, :approved, :plan)
        if offer
          agreement!(offer, from, approved)
          raise InvalidAppointmentResult unless offer["plan"].except("binding").eql?(plan)
          plan = plan!(plan, expected)
          digest = confirmation("offer", offer)
        else
          raise InvalidAppointmentResult unless from.nil? && approved == false && plan.nil?
        end
        { version: version, expected_end: expected, from: from, approved: approved, plan: plan, confirmation: digest,
          segments: paid_segments!(expected) }
      end

      def agreement!(offer, from, approved)
        roles = { "buyer" => @parent.user_id, "worker" => @user.id }
        raise InvalidAppointmentResult unless offer.is_a?(Hash) && roles.key?(from) && offer["from"] == from &&
          offer["key"].is_a?(String) && /\A[0-9a-f]{48}\z/.match?(offer["key"]) && offer["plan"].is_a?(Hash) &&
          offer["plan"]["binding"] == Rules.binding_key(@parent) && offer[from].is_a?(Hash) &&
          approved == roles.keys.all? { |role| offer.key?(role) }
        roles.each do |role, id|
          next unless offer.key?(role)
          signature = offer[role]
          raise InvalidAppointmentResult unless signature.is_a?(Hash) && signature["id"].eql?(id) &&
            appointment_integer?(signature["version"]) && signature["version"] < @parent.lock_version &&
            signature["at"].is_a?(String) && Time.iso8601(signature["at"]) <= Time.current
        end
        other = from == "buyer" ? "worker" : "buyer"
        raise InvalidAppointmentResult if approved && offer[other]["version"] <= offer[from]["version"]
      end

      def plan!(raw, expected)
        values = raw.slice(*PLAN)
        minutes, unit, cents, units, payable, start, finish = values.values_at(*PLAN)
        rule = @parent.snapshot["overtime"]
        raise InvalidAppointmentResult unless [ minutes, unit, cents, units, payable ].all? { |n| quantity?(n) } &&
          rule.is_a?(Hash) && rule.values_at("unit_minutes", "unit_cents").eql?([ unit, cents ]) &&
          minutes == unit * units && payable == cents * units && start.is_a?(String) && finish.is_a?(String)
        from, to = Time.iso8601(start), Time.iso8601(finish)
        raise InvalidAppointmentResult unless from + minutes.minutes == to && appointment_time!(from) == expected
        values.merge("start_at" => expected, "end_at" => appointment_time!(to))
      end

      # Project only the effective intervals. Never serialize the ledger,
      # payment labels, private signatures or the buyer's pending checkout.
      def paid_segments!(expected)
        ledger = ::Appointments::OvertimeLedger.new(@parent)
        cursor = ledger.base_end
        @paid = ledger.paid
        segments = @paid.map do |row|
          offer = row.checkout["agreement"]
          raise InvalidAppointmentResult unless offer.is_a?(Hash) && appointment_number?(row.order_no) && appointment_integer?(row.lock_version)
          agreement!(offer, offer["from"], true)
          plan = plan!(Rules.verify_segment!(@parent, row), appointment_time!(cursor))
          cursor += plan["minutes"].minutes
          { segment_number: row.order_no, segment_version: row.lock_version, status: row.status, minutes: plan["minutes"],
            start_at: plan["start_at"], end_at: plan["end_at"], started_at: staff_time(row.fulfillment["started_at"]),
            ended_at: staff_time(row.fulfillment["ended_at"]), partial: row.details["partial"] == true }
        end
        raise InvalidAppointmentResult unless appointment_time!(cursor) == expected
        segments
      end

      def changed!(prior, revision, plan, from, approved)
        @parent.reload
        verify_round!
        result = progress!
        raise InvalidAppointmentResult unless result[:version] == revision && revision > prior[:version] &&
          result.values_at(:expected_end, :plan, :from, :approved) == [ prior[:expected_end], plan, from, approved ]
        result
      end

      def change_segment!(step, current)
        row = @paid.find { |record| record.order_no == @segment }
        raise Patients::Denied unless row
        raise InvalidAppointmentResult unless row.lock_version == @input["segment_version"]
        args = { version: current[:version], segment: row.id }
        entering = step == :enter
        revision = entering ? @flow.enter!(@parent.id, **args) : @flow.finish!(@parent.id, **args)
        result = changed!(current, revision, current[:plan], current[:from], current[:approved])
        saved = result[:segments].find { |item| item[:segment_number] == @segment }
        raise InvalidAppointmentResult unless saved && saved[:segment_version] > row.lock_version && saved[:started_at] &&
          saved[:status] == (entering ? "in_service" : "pending_completion") && saved[:ended_at].nil? == entering
        result
      end
    end
  end
end
