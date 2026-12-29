module Api
  module MiniProgram
    class AppointmentComplaintsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Complaints = ::Appointments::Complaint
      Case = ::Appointments::ComplaintCase
      Receiver = ::Appointments::PaymentReceiver

      # Keep the official two transactions around the upload. Recheck the
      # selected rows in each one and verify the receipt before commit.
      class CheckedSession < MiniProgramRole::BuyerSession
        def initialize(app:, token:, role_version:, &check)
          super
          @check = check
        end

        def transaction(**options)
          super { |user, identity| @check.call(user) { yield user, identity } }
        end
      end

      rescue_from ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique do
        render_error(:conflict, "complaint_unavailable", "暂时无法办理，请刷新原预约后核对")
      end
      rescue_from MediaUpload::Invalid do
        render_error(:unprocessable_content, "invalid_complaint_image", "请核对图片格式，图片总计不超过 10 MB，超限请压缩后提交")
      end
      rescue_from MediaUpload::Failed do
        render_error(:service_unavailable, "complaint_upload_unavailable", "材料未能保存，请先核对原投诉")
      end

      def create
        with_appointment_request(invalid: "invalid_complaint", unavailable: "complaint_unavailable") do |_session, scope, body, number|
          id = scope.pick(:id) || raise(Patients::Denied)
          fields = %w[key type description]
          fields << "scope" if body.key?("scope")
          appointment_fields!(body, *fields)
          key, type, description = body.values_at("key", "type", "description")
          raise InvalidAppointmentInput unless key.is_a?(String) && /\A[a-zA-Z0-9_-]{1,64}\z/.match?(key) &&
            Case::TYPES.include?(type) && description.is_a?(String) && description.present?

          @digest = ::Appointments::Checkout.fingerprint(key)
          @note = ::Appointments::Change.note(description)
          @proofs = ComplaintProofs.new(@photos || [], id, @digest)
          @versions = targets!(id, number, body)
          @ids = @versions.keys.sort
          submit = -> { checked_request(scope.where(id: id), id, number, body) }
          @photos ? submit.call : Order.transaction(requires_new: true) { submit.call }
        end
      end

      def materials
        with_materials do |_session, order, item, attachments|
          raise InvalidAppointmentInput unless request.query_string.empty? && request.raw_post.to_s.empty? && request.request_parameters.empty?
          { scope: affected!(order, item), photo_count: attachments.size }
        end
      end

      # A protected image is only opened on an explicit, audited request.
      # The caller never supplies an Active Storage reference or a URL.
      def read
        with_materials do |session, order, item, attachments|
          body = appointment_json!
          appointment_fields!(body, "complaint_version", "position")
          position = body["position"]
          raise InvalidAppointmentInput unless appointment_integer?(body["complaint_version"], 1) && appointment_integer?(position, 1)
          raise InvalidAppointmentResult unless order.lock_version == body["version"] && item["version"] == body["complaint_version"]
          attachment = attachments[position - 1] || raise(Patients::Denied)
          affected!(order, item)
          data = Complaints.photo(session, order.id, no: item["no"], attachment_id: attachment.id)
          ComplaintProofs.image(data).merge(position: position)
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

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :payload, :photo, :image_base64 ])
        super
      end

      def appointment_json!
        return super unless action_name == "create" && request.media_type == "multipart/form-data"
        fields = request.request_parameters
        names = request.request_parameters_list&.map(&:first)
        raise InvalidAppointmentInput unless request.query_string.empty? && names && names.count("payload") == 1 &&
          fields["payload"].is_a?(String) && names.size > 1 && (names - %w[payload photos[]]).empty? &&
          fields["photos"].is_a?(Array) && fields["photos"].size == names.size - 1 &&
          fields["photos"].all? { |file| file.is_a?(ActionDispatch::Http::UploadedFile) }

        @photos = fields["photos"]
        body = JSON.parse(fields["payload"], allow_duplicate_key: false)
        raise InvalidAppointmentInput unless body.is_a?(Hash) && appointment_integer?(body["version"])
        body
      rescue JSON::ParserError
        raise InvalidAppointmentInput
      end

      def targets!(id, number, body)
        return { id => body["version"] } unless body.key?("scope")
        scope = body["scope"]
        raise InvalidAppointmentInput unless scope.is_a?(Hash) && scope.keys.sort == %w[original segments] &&
          [ true, false ].include?(scope["original"]) && scope["segments"].is_a?(Array)
        versions = {}
        scope["segments"].each do |row|
          raise InvalidAppointmentInput unless row.is_a?(Hash) && row.keys.sort == %w[number version] &&
            appointment_number?(row["number"]) && row["number"] != number && !versions.key?(row["number"]) &&
            appointment_integer?(row["version"])
          versions[row["number"]] = row["version"]
        end
        raise InvalidAppointmentInput unless scope["original"] || versions.any?
        rows = Order.for_parents(id).where(user_id: @user.id, order_no: versions.keys).pluck(:id, :order_no)
        raise Patients::Denied unless rows.size == versions.size
        targets = rows.to_h { |row_id, no| [ row_id, versions.fetch(no) ] }
        targets[id] = body["version"] if scope["original"]
        targets
      end

      def checked_request(scope, id, number, body)
        result = receipt = nil
        session = buyer_session(CheckedSession) do |actor, &execute|
          raise Patients::Denied unless actor.id == @user.id
          Receiver.locked(scope) do |order|
            prior = Case.all(order).find { |task| task.item["key"] == @digest }
            unless prior
              raise InvalidAppointmentResult unless order.lock_version == body["version"]
              selected_rows(order, @ids).each do |row|
                raise InvalidAppointmentResult unless row.lock_version == @versions.fetch(row.id)
              end
            end
            value = execute.call
            if value.is_a?(Hash)
              result = value
              receipt = verified_receipt!(order.reload, body, value, prior)
            end
            value
          end
        end
        outcome = Complaints.request!(session, id, version: body["version"], key: body["key"], type: body["type"],
          description: @note, row_ids: @ids, photos: @proofs.files)
        raise InvalidAppointmentResult unless receipt && outcome == result
        ActiveSupport::JSON.encode(receipt.merge(number: number))
      end

      def verified_receipt!(order, body, progress, prior)
        receipt = complaint_result!(order.id, progress) do |item, cases|
          raise InvalidAppointmentResult unless item["key"] == @digest && item["type"] == body["type"] &&
            progress["description"] == @note && item["row_ids"] == @ids && progress["attachment_ids"] == item["attachment_ids"] &&
            cases.values.one? { |entry| entry.is_a?(Hash) && entry["key"] == @digest } &&
            (prior ? prior.item == item : item["version"] == 1 && order.lock_version > body["version"])
          @proofs.verify!(order, item, replay: prior.present?)
        end
        if @photos || body.key?("scope")
          item = Case.find!(order, receipt[:no]).item
          receipt.merge!(scope: affected!(order, item), photo_count: @proofs.files.size)
        end
        receipt
      end

      def selected_rows(order, ids)
        raise InvalidAppointmentResult unless ids.is_a?(Array) && ids.any? &&
          ids.all? { |id| appointment_integer?(id, 1) } && ids == ids.uniq.sort
        others = ids - [ order.id ]
        return [] if others.empty?
        rows = ::Appointments::OvertimeLedger.new(order).rows.select { |row| others.include?(row.id) }
        raise InvalidAppointmentResult unless rows.map(&:id) == others
        rows.each { |row| ::Appointments::OvertimeRules.verify_segment!(order, row) }
      end

      def affected!(order, item)
        rows = selected_rows(order, item["row_ids"])
        segments = rows.map do |row|
          link = item.slice("no", "event_id", "status", "version", "submitted_at", "closed_at", "withdrawn_at")
          raise InvalidAppointmentResult unless row.details.dig("complaints", item["no"]) == link &&
            appointment_number?(row.order_no) && appointment_integer?(row.lock_version)
          { number: row.order_no, version: row.lock_version }
        end
        { original: item["row_ids"].include?(order.id), segments: segments }
      end

      def with_materials
        number, no = request.path_parameters.values_at(:number, :no)
        return head :not_found unless appointment_number?(number) && appointment_number?(no)
        session = buyer_session
        encoded = session.transaction do |buyer|
          raise Patients::Denied unless buyer.id == @user.id
          scope = Order.appointments.where(user_id: buyer.id, order_no: number)
          raise Patients::Denied unless scope.exists?
          Receiver.locked(scope) do |order|
            task = Case.find!(order, no)
            receipt = complaint_result!(order.id, task.progress) do |item, cases|
              raise InvalidAppointmentResult unless item["no"] == no && item["key"].is_a?(String) &&
                cases.values.one? { |entry| entry.is_a?(Hash) && entry["key"] == item["key"] }
            end
            fields = yield(session, order, task.item, ComplaintProofs.attachments(order, task.item))
            ActiveSupport::JSON.encode(receipt.merge(fields).merge(number: number))
          end
        end
        render json: encoded
      rescue InvalidAppointmentInput
        render_error(:bad_request, "invalid_complaint", "请核对原投诉及材料")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidAppointmentResult, MediaUpload::Invalid, Catalog::Error, Payments::Error, ActiveRecord::StaleObjectError,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, KeyError, TypeError, ArgumentError, JSON::GeneratorError
        render_error(:conflict, "complaint_unavailable", "暂不能查看，请重新核对原投诉和凭证")
      end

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
