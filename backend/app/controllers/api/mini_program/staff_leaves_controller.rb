module Api
  module MiniProgram
    class StaffLeavesController < BaseController
      wrap_parameters false

      class Invalid < StandardError; end
      class Unavailable < StandardError; end
      Leave = ::Appointments::Leave
      Change = ::Appointments::Change
      MAX = 9_007_199_254_740_991

      def index
        perform do
          items = Leave.mine(@session).map { |row| leave_item(row) }
          { items: items }
        end
      end

      def preview
        perform(:start_at, :end_at) { |body| quote(body) }
      end

      def create
        perform(:start_at, :end_at, :key, :reason, :confirmation) do |body|
          key = body["key"]
          raise Invalid unless key.is_a?(String) && /\A[A-Za-z0-9_-]{1,100}\z/.match?(key) && token?(body["confirmation"])
          reason = note!(body["reason"])
          offered = quote(body)
          raise Unavailable unless ActiveSupport::SecurityUtils.secure_compare(offered[:confirmation], body["confirmation"])

          ids = @person.schedule.fetch("leaves", []).pluck("no")
          no = Leave.file!(@session, key: key, reason: reason, **@period)
          raise Unavailable if ids.include?(no)
          result = mine!(no)
          unless result.values_at(:status, :version, :reason, :start_at, :end_at, :pending_orders) ==
              [ "pending", 1, reason, offered[:start_at], offered[:end_at], offered[:items].size ]
            raise Unavailable
          end
          stored = @person.reload.schedule.fetch("leaves").find { |row| row["no"] == no }
          raise Unavailable unless stored && stored["items"] == @expected_items
          result
        end
      end

      def withdraw
        perform(:version) do |body|
          no = path_number(:no)
          raise Invalid unless integer?(body["version"], 1)
          Leave.withdraw!(@session, no: no, version: body["version"])
          result = mine!(no)
          raise Unavailable unless result[:status] == "withdrawn" && result[:version] == body["version"] + 1
          result
        end
      end

      def availability
        perform { preference.read }
      end

      def change_availability
        perform(:version, :status) do |body|
          status = body["status"]
          raise Invalid unless token?(body["version"]) && status.is_a?(Integer) && status.in?([ 1, 4 ])
          preference.update!(version: body["version"], status: status)
        end
      end

      def request_exit
        perform(:reason, :version) do |body|
          raise Invalid unless integer?(body["version"])
          order, attempt = exit_target
          version = Change.exit!(@session, order.id, version: body["version"], attempt: attempt, reason: note!(body["reason"]))
          result = outcome(order, attempt)
          unless integer?(version) && version == body["version"] + 1 && result[:status] == "pending" &&
              order.reload.lock_version == version && order.assignment["attempt_no"] == attempt &&
              order.assignment.dig("exit", "status") == "pending" && order.assignment["taker_user_id"] == @user.id
            raise Unavailable
          end
          result.merge(version: version)
        end
      end

      def exit_result
        perform { outcome(*exit_target) }
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:reason|key|confirmation|version)\z/i ])
        super
      end

      def perform(*fields)
        body = input!(fields)
        @session = MiniProgramRole::StaffSession.new(app: @app, token: session_token, role_version: role_version)
        encoded = @session.transaction do |user, proof|
          raise Patients::Denied unless user.id == @user.id
          check_schedule!(proof) if action_name.in?(%w[index create preview withdraw])
          ActiveSupport::JSON.encode(yield body)
        end
        raise Unavailable unless encoded
        render json: encoded
      rescue Invalid, JSON::ParserError
        render_error(:bad_request, "invalid_staff_request", "请核对办理内容")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue Unavailable, Catalog::Error, Payments::Error, ActiveRecord::RecordInvalid, ActiveRecord::StaleObjectError,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, KeyError, ArgumentError, TypeError, JSON::GeneratorError
        render_error(:conflict, "staff_request_unavailable", "安排已变化，请刷新后重新核对")
      end

      # The stored schedule predates the app API. Do not let malformed historic
      # data become an empty calendar or a successful confirmation.
      def check_schedule!(proof)
        @person = Taker.live.lock.find_by!(user: @user, status: [ 1, 4 ])
        raise Patients::Denied unless MiniProgramRole.current_worker?(proof, @person)
        schedule = @person.schedule
        raise Unavailable unless schedule.is_a?(Hash)
        rows = schedule.fetch("leaves", [])
        raise Unavailable unless rows.is_a?(Array) && rows.all? { |row| row.is_a?(Hash) }
        rows.each do |row|
          raise Unavailable unless integer?(row["user_id"], 1) && number?(row["no"]) && integer?(row["version"], 1)
          next unless row["user_id"] == @user.id
          %w[history items].each do |key|
            raise Unavailable unless row[key].is_a?(Array) && row[key].all? { |item| item.is_a?(Hash) }
          end
        end
        raise Unavailable unless rows.pluck("no").uniq.size == rows.size
      end

      def input!(fields)
        raise Invalid unless request.query_string.empty?
        if fields.empty?
          raise Invalid unless request.raw_post.to_s.empty? && request.request_parameters.empty?
          return
        end
        raise Invalid unless request.media_type == "application/json"
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise Invalid unless body.is_a?(Hash) && body.keys.sort == fields.map(&:to_s).sort
        body
      end

      def preference = MiniProgramRole::Availability.new(@session, role_version: role_version)
      def integer?(value, min = 0) = value.is_a?(Integer) && value.between?(min, MAX)
      def number?(value) = value.is_a?(String) && BusinessNumber::FORMAT.match?(value)
      def token?(value) = value.is_a?(String) && MiniProgramRole::VERSION.match?(value)

      def path_number(key)
        value = request.path_parameters[key]
        raise Patients::Denied unless number?(value)
        value
      end

      def note!(value)
        raise Invalid if value.is_a?(String) && value.include?("\0")
        Change.note(value)
      rescue Catalog::Error
        raise Invalid
      end

      def instant!(value)
        raise Invalid unless value.is_a?(String) && /\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z\z/.match?(value)
        time = Time.iso8601(value)
        raise Invalid unless time.utc.iso8601(3) == value
        time.in_time_zone
      rescue ArgumentError
        raise Invalid
      end

      # Leave.preview intentionally exposes only times and types. Bind this
      # confirmation to the underlying locked rounds too. Another appointment
      # can replace one without changing the public time or type.
      def quote(body)
        @period = { start_at: instant!(body["start_at"]), end_at: instant!(body["end_at"]) }
        raise Invalid unless @period[:start_at] < @period[:end_at]
        items = Leave.preview(@session, **@period)
        revisions = affected_revisions
        raise Unavailable unless items == @expected_items.map { |item| item.slice("at", "kind") }
        values = [ role_version, @person.id, @person.updated_at.iso8601(6), @person.schedule.fetch("leaves", []).pluck("no", "version"),
          body["start_at"], body["end_at"], @expected_items, revisions ]
        key = Rails.application.key_generator.generate_key("staff-leave-preview-v1")
        token = OpenSSL::HMAC.hexdigest("SHA256", key, values.to_json)
        list = items.map do |item|
          raise Unavailable unless Leave::KINDS.key?(item["kind"])
          { at: Time.iso8601(item.fetch("at")).utc.iso8601(3), kind: item["kind"] }
        end
        { start_at: body["start_at"], end_at: body["end_at"], items: list, confirmation: token }
      end

      def affected_revisions
        facts = ::Appointments::Calendar.for(taker_ids: [ @person.id ]).select do |fact|
          fact[:taker_id] == @person.id && TakerCommitments.start_of(fact) < @period[:end_at] &&
            TakerCommitments.finish_of(fact) > @period[:start_at]
        end
        orders = Order.where(id: facts.pluck(:order_id)).order(:id).lock("FOR SHARE NOWAIT").index_by(&:id)
        @expected_items = facts.map do |fact|
          row = orders.fetch(fact.fetch(:order_id))
          raise Unavailable unless row.scheduled_at && row.lock_version == fact.fetch(:version)
          attempt = row.assignment["attempt_no"]
          raise Unavailable unless number?(attempt) || (attempt.nil? && fact[:state].in?(%i[held payment_unknown]))
          { "id" => row.id, "attempt" => attempt, "at" => row.scheduled_at.iso8601, "kind" => fact[:state].to_s }
        end
        facts.pluck(:version)
      end

      def mine!(no)
        rows = Leave.mine(@session).select { |row| row["no"] == no }
        raise Unavailable unless rows.one?
        leave_item(rows.first)
      end

      def leave_item(row)
        start_at, end_at = Leave.times(row)
        status = row.fetch("status")
        unless number?(row["no"]) && integer?(row["version"], 1) && integer?(row["pending_orders"]) &&
            start_at < end_at && Leave::STATES.key?(status) && row.fetch("reason") == Change.note(row["reason"]) &&
            (row["opinion"].nil? || row["opinion"] == Change.note(row["opinion"]))
          raise Unavailable
        end
        { no: row["no"], version: row["version"], status: status, pending_orders: row["pending_orders"],
          start_at: start_at.utc.iso8601(3), end_at: end_at.utc.iso8601(3), reason: row["reason"], opinion: row["opinion"] }
      end

      def exit_target
        attempt = path_number(:attempt_no)
        [ Order.appointments.select(:id, :order_no).find_by!(order_no: path_number(:number)), attempt ]
      end

      def outcome(order, attempt)
        row = Change.exit_result(@session, id: order.id, attempt: attempt)
        status, opinion = row.values_at("status", "opinion")
        unless status.in?(%w[pending approved rejected]) && (status == "pending" ? opinion.nil? : Change.note(opinion) == opinion)
          raise Unavailable
        end
        { number: order.order_no, attempt_no: attempt, status: status, opinion: opinion }
      end
    end
  end
end
