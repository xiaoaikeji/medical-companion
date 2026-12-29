module Api
  module MiniProgram
    class AppointmentOvertimesController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Rules = ::Appointments::OvertimeRules
      PLAN = %w[minutes unit_minutes unit_cents units payable start_at end_at].freeze
      LIMIT = 2_147_483_647

      def show = handle(:read)
      def preview = handle(:preview)
      def proposal = handle(:proposal)
      def response_to_offer = handle(:response)
      def purchase = handle(:purchase)

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:confirmation|ticket)\z/i ])
        super
      end

      def handle(stage)
        number = request.path_parameters[:number]
        return head :not_found unless appointment_number?(number)
        @input = input!(stage)
        session = Patients::Session.new(app: @app, token: session_token)
        @flow = ::Appointments::Overtime.new(session)
        encoded = session.transaction do |buyer, identity|
          raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id
          scope = Order.appointments.where(user_id: buyer.id, order_no: number)
          raise Patients::Denied unless scope.exists?
          ::Appointments::PaymentReceiver.locked(scope) do |parent|
            @parent = parent
            raise InvalidAppointmentResult unless stage == :read || parent.lock_version == @input["version"]
            result = dispatch_stage(stage)
            ActiveSupport::JSON.encode(result.merge(number: number))
          rescue Rules::ExistingConflict => error
            # Overtime records the problem on the existing booking before
            # raising. Keep that verified handoff, but no other failed write.
            raise InvalidAppointmentResult unless parent.reload.details["overtime_problem"] == error.message
            :review
          end
        end
        if encoded == :review
          return render_error(:conflict, "overtime_review", "原服务安排需客服核实")
        end
        render json: encoded
      rescue InvalidAppointmentInput
        render_error(:bad_request, "invalid_overtime", "请核对加时选择")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidAppointmentResult, Catalog::Error, Payments::Error, Marketing::Error, Points::Error,
          ActiveRecord::StaleObjectError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, KeyError, TypeError, ArgumentError, JSON::GeneratorError
        render_error(:conflict, "overtime_unavailable", "请刷新原预约，核对加时和补款记录")
      end

      def input!(stage)
        if stage == :read
          raise InvalidAppointmentInput unless request.query_string.empty? && request.raw_post.to_s.empty? && request.request_parameters.empty?
          return
        end

        body = appointment_json!
        fields = [ "minutes" ]
        fields += %w[payable confirmation] unless stage == :preview
        fields << "decision" if stage == :response
        appointment_fields!(body, *fields)
        raise InvalidAppointmentInput unless quantity?(body["minutes"])
        if stage != :preview
          raise InvalidAppointmentInput unless quantity?(body["payable"]) && body["confirmation"].is_a?(String) &&
            body["confirmation"].match?(/\A[0-9a-f]{64}\z/)
        end
        raise InvalidAppointmentInput if stage == :response && !%w[agree decline].include?(body["decision"])
        body
      end

      def quantity?(value) = value.is_a?(Integer) && value.between?(1, LIMIT)

      def dispatch_stage(stage)
        current = current!
        return current if stage == :read
        if stage.in?(%i[preview proposal])
          raise InvalidAppointmentResult if current[:plan]
          return preview_or_propose!(current, stage)
        end

        confirm!(current)
        return purchase!(current) if stage == :purchase

        agree = @input["decision"] == "agree"
        raise InvalidAppointmentResult if agree && (current[:from] != "worker" || current[:approved])
        revision = agree ? @flow.agree!(@parent.id, version: current[:version]) : @flow.decline!(@parent.id, version: current[:version])
        changed!(current, revision, agree ? current[:plan] : nil, agree ? "worker" : nil, agree)
      end

      def preview_or_propose!(current, stage)
        minutes = @input["minutes"]
        raw = @flow.preview(@parent.id, version: current[:version], minutes: minutes)
        ticket = raw.fetch("ticket")
        raise InvalidAppointmentResult unless ticket.is_a?(String) && ticket.present?
        plan = plan!(raw, current[:expected_end])
        quote = { version: current[:version], plan: plan, confirmation: confirmation("preview", ticket) }
        return quote if stage == :preview

        confirm!(quote)
        revision = @flow.propose!(@parent.id, version: current[:version], minutes: minutes, ticket: ticket)
        changed!(current, revision, plan, "buyer", false)
      end

      def confirm!(current)
        raise InvalidAppointmentResult unless current[:plan] && current[:plan].values_at("minutes", "payable") == @input.values_at("minutes", "payable") &&
          ActiveSupport::SecurityUtils.secure_compare(current[:confirmation], @input["confirmation"])
      end

      def confirmation(stage, evidence)
        ::Appointments::Checkout.fingerprint([ "overtime", stage, @app.id, @user.id, @identity.id, @parent.id,
          @parent.order_no, @parent.lock_version, evidence ].to_json)
      end

      def current!
        offer = @parent.details["overtime_offer"]
        raise InvalidAppointmentResult unless offer.nil? || (offer.is_a?(Hash) && offer["plan"].is_a?(Hash))
        state = @flow.read(@parent.id)
        version = state.fetch(:version)
        raise InvalidAppointmentResult unless appointment_integer?(version) && version == @parent.lock_version
        expected = appointment_time!(state.fetch(:expected_end))
        verify_extensions!(expected) if state.fetch(:segments).any?
        from, approved, plan = state.values_at(:from, :approved, :plan)
        if offer
          verify_offer!(offer, from, approved, plan)
          plan = plan!(plan, expected)
          confirmation = confirmation("offer", offer)
        else
          raise InvalidAppointmentResult unless from.nil? && approved == false && plan.nil?
        end
        { version: version, expected_end: expected, from: from, approved: approved, plan: plan, confirmation: confirmation }
      end

      # The public end time may only include verified extensions of this
      # booking. Never expose the internal segment rows returned by read.
      def verify_extensions!(expected)
        ledger = ::Appointments::OvertimeLedger.new(@parent)
        cursor = ledger.base_end
        ledger.paid.each do |row|
          agreement = row.checkout["agreement"]
          raise InvalidAppointmentResult unless agreement.is_a?(Hash) && agreement["plan"].is_a?(Hash)
          plan = Rules.verify_segment!(@parent, row)
          plan!(plan, appointment_time!(cursor))
          cursor += plan["minutes"].minutes
        end
        raise InvalidAppointmentResult unless appointment_time!(cursor) == expected
      end

      def verify_offer!(offer, from, approved, plan)
        raise InvalidAppointmentResult unless %w[buyer worker].include?(from) && offer["from"] == from &&
          offer["key"].is_a?(String) && offer["key"].match?(/\A[0-9a-f]{48}\z/) &&
          offer["plan"].except("binding").eql?(plan) && offer["plan"]["binding"] == Rules.binding_key(@parent)
        roles = { "buyer" => @user.id, "worker" => @parent.assignment["taker_user_id"] }
        raise InvalidAppointmentResult unless roles.values.uniq.size == 2 && offer[from].is_a?(Hash) &&
          approved == roles.keys.all? { |role| offer.key?(role) }
        roles.each do |role, id|
          next unless offer.key?(role)
          signature = offer[role]
          raise InvalidAppointmentResult unless signature.is_a?(Hash) && signature["id"].eql?(id) &&
            appointment_integer?(signature["version"]) && signature["version"] < @parent.lock_version &&
            signature["at"].is_a?(String) && Time.iso8601(signature["at"]) <= Time.current
        end
        if approved
          other = from == "buyer" ? "worker" : "buyer"
          raise InvalidAppointmentResult unless offer[other]["version"] > offer[from]["version"]
        end
      end

      def plan!(plan, expected)
        values = plan.slice(*PLAN)
        minutes, unit, cents, units, payable, start, finish = values.values_at(*PLAN)
        rule = @parent.snapshot["overtime"]
        raise InvalidAppointmentResult unless [ minutes, unit, cents, units, payable ].all? { |n| quantity?(n) } &&
          rule.is_a?(Hash) && rule.values_at("unit_minutes", "unit_cents").eql?([ unit, cents ]) &&
          minutes == unit * units && payable == cents * units && start.is_a?(String) && finish.is_a?(String)
        from, to = Time.iso8601(start), Time.iso8601(finish)
        raise InvalidAppointmentResult unless from + minutes.minutes == to && appointment_time!(from) == expected
        values.merge("start_at" => expected, "end_at" => appointment_time!(to))
      end

      def changed!(prior, revision, plan, from, approved)
        @parent.reload
        result = current!
        raise InvalidAppointmentResult unless result[:version] == revision && revision > prior[:version] &&
          result.values_at(:expected_end, :plan, :from, :approved) == [ prior[:expected_end], plan, from, approved ]
        result
      end

      def purchase!(current)
        raise InvalidAppointmentResult unless current[:approved]
        agreement = @parent.details.fetch("overtime_offer")
        id = @flow.purchase!(@parent.id, version: current[:version])
        @parent.reload
        segment = Order.for_parents(@parent.id).where(status: "pending_payment").lock.to_a
        raise InvalidAppointmentResult unless segment.one? && segment.first.id == id && @parent.lock_version > current[:version] &&
          appointment_integer?(@parent.lock_version) && !@parent.details.key?("overtime_offer")
        row = segment.first
        raise InvalidAppointmentResult unless row.checkout["agreement"] == agreement
        plan = Rules.verify_segment!(@parent, row)
        raise InvalidAppointmentResult unless plan!(plan, current[:expected_end]) == current[:plan] &&
          appointment_number?(row.order_no) && appointment_integer?(row.lock_version) && row.payment_status == "unpaid" &&
          !row.payment_no && row.refund_status == "none" && row.amount_due == @input["payable"] && row.expires_at&.future? &&
          row.details["extra_hold"] == plan.slice("start_at", "end_at")
        { version: @parent.lock_version, segment_number: row.order_no, segment_version: row.lock_version,
          minutes: plan["minutes"], amount_due: row.amount_due, expires_at: appointment_time!(row.expires_at) }
      end
    end
  end
end
