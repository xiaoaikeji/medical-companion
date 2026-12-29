module Api
  module MiniProgram
    class PatientActionsController < BaseController
      include AccountPagination
      include PatientDocumentInput
      wrap_parameters false

      class InvalidInput < StandardError; end

      def archived
        scope = Patient.archived.select(:id, :name, :relationship, :lock_version, :deleted_at)
        render_account_page(scope, "已删除档案") do |page|
          page.map do |row|
            { id: row.id, version: row.lock_version, name: row.name, relationship: row.relationship,
              archived_at: row.deleted_at.utc.iso8601(3) }
          end
        end
      end

      def archive
        change do |registry, id, body|
          raise InvalidInput unless body.keys.sort == %w[reason version] && %w[unused duplicate mistake].include?(body["reason"])
          registry.archive!(id, version: body["version"], reason: body["reason"]).slice(:id, :version)
        end
      end

      def restore
        change do |registry, id, body|
          raise InvalidInput unless %w[needed mistake].include?(body["reason"]) && (body.keys - %w[reason version replace_self]).empty?
          pair = body["replace_self"]
          if body.key?("replace_self")
            raise InvalidInput unless pair.is_a?(Array) && pair.length == 2 && integer?(pair.first, 1) && integer?(pair.last)
          end
          registry.restore!(id, version: body["version"], reason: body["reason"], replace_self: pair).slice(:id, :version)
        end
      end

      def documents
        unless request.query_string.empty? && request.raw_post.to_s.empty? && request.request_parameters.empty?
          return render_error(:bad_request, "invalid_query", "证件状态不接受查询条件")
        end
        result = with_current_user { document_status(Directory.id(request.path_parameters[:id])) }
        return unavailable unless result
        render json: result
      end

      def save_document
        change do |registry, id, body|
          field = document_field(body, clear: true)
          raise InvalidInput unless field && body.size == 2
          result = registry.update!(id, version: body["version"], values: { field => body[field.to_s] })
          status = document_status(id)
          raise Patients::Denied unless status && status[:version] == result[:version]
          status
        end
      end

      private

      def integer?(value, minimum = 0)
        value.is_a?(Integer) && value.between?(minimum, MAX_SAFE_INTEGER)
      end

      def change
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless body.is_a?(Hash) && integer?(body["version"])
        id = Directory.id(request.path_parameters[:id])
        return unavailable unless integer?(id, 1)
        session = Patients::Session.new(app: @app, token: session_token)
        encoded = session.transaction do |owner, identity|
          raise Patients::Denied unless owner.id == @user.id && identity.id == @identity.id
          ActiveSupport::JSON.encode(yield(Patients::Registry.new(session), id, body))
        end
        render json: encoded
      rescue JSON::ParserError, InvalidInput
        render_error(:bad_request, "invalid_patient_action", "请核对档案和本次操作")
      rescue Patients::Registry::Confirmation => error
        render_error(:conflict, "patient_confirmation_required", error.message)
      rescue Patients::Registry::UnverifiedDependencies
        render_error(:conflict, "patient_dependencies_unverified", "订单和绑定权益尚未核实，暂不能删除")
      rescue Patients::Registry::Stale, ActiveRecord::StaleObjectError, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
        render_error(:conflict, "patient_changed", "档案已变化，请刷新后再操作")
      rescue Patients::Conflict => error
        render_error(:unprocessable_content, "invalid_patient", error.message)
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { unavailable }
      end

      def unavailable
        render_error(:not_found, "patient_unavailable", "档案不可用，请重新读取名单")
      end

      def document_status(id)
        row = Patient.active.where(user: @user).select(:id, :lock_version,
          "id_number IS NOT NULL AS has_id", "insurance_number IS NOT NULL AS has_insurance").find_by(id: id)
        return unless row

        { id: row.id, version: row.lock_version, saved: [ (1 if row.has_id), (2 if row.has_insurance) ].compact }
      end
    end
  end
end
