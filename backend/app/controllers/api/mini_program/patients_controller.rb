module Api
  module MiniProgram
    class PatientsController < BaseController
      wrap_parameters false

      def index
        if request.query_parameters.any? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "家庭档案列表不接受查询条件")
        end

        result = with_current_user do
          { items: patient_choices, patient_limit: Directory.patient_limit }
        end
        render json: result
      end

      def show
        if request.query_parameters.any? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "家庭档案不接受查询条件")
        end

        result = with_current_user do
          row = Patient.active.where(user: @user).select(:id, :lock_version, :name, :relationship, :birthday, :phone, :profile)
            .find_by(id: Directory.id(params[:id]))
          editable_details(row) if row
        end
        return patient_unavailable unless result

        render json: result
      end

      def create
        body = request.request_parameters
        form = body["patient_form"]
        names = body["same_name"]
        previous = body["replace_self"]
        unless valid_submission?(body, form, names, previous)
          return render_error(:bad_request, "invalid_patient_form", "请核对档案字段")
        end

        session = Patients::Session.new(app: @app, token: session_token)
        result = Patients::Registry.new(session).create!(form, same_name: names, replace_self: previous)
        render json: result.slice(:id, :version), status: :created
      rescue Patients::Registry::Confirmation => error
        # 引导重读本账号当前名单。Registry 的 choices 还包含证件提示，不对外返回。
        render_error(:conflict, "patient_confirmation_required", error.message)
      rescue Patients::Conflict => error
        render_error(:unprocessable_content, "invalid_patient", error.message)
      rescue Patients::Denied
        # 事务内再核期间可能已停用或退出，沿用原应用、会话和账号错误契约。
        with_current_user { render_error(:forbidden, "patient_unavailable", "暂时无法核对档案") }
      end

      def update
        body = request.request_parameters
        version = body["version"]
        form = body["patient_form"]
        previous = body["replace_self"]
        unless version.is_a?(Integer) && version >= 0 && form.present? && valid_submission?(body, form, nil, previous)
          return render_error(:bad_request, "invalid_patient_form", "请核对档案字段和版本")
        end

        session = Patients::Session.new(app: @app, token: session_token)
        result = Patients::Registry.new(session).update!(params[:id], version: version, values: form,
          replace_self: previous, partial_profile: true)
        render json: result.slice(:id, :version)
      rescue Patients::Registry::Stale => error
        render_error(:conflict, "patient_changed", error.message)
      rescue Patients::Registry::Confirmation => error
        render_error(:conflict, "patient_confirmation_required", error.message)
      rescue Patients::Conflict => error
        render_error(:unprocessable_content, "invalid_patient", error.message)
      rescue Patients::Denied
        with_current_user { patient_unavailable }
      end

      private

      def patient_unavailable
        render_error(:not_found, "patient_unavailable", "档案不可用，请重新读取名单")
      end

      def editable_details(row)
        details = row.profile.slice("languages", "mobility", "care_needs")
        if (contact = row.profile["emergency_contact"])
          details["emergency_contact"] = { name: contact["name"], phone_tail: phone_tail(contact["phone"]) }
        end
        { id: row.id, version: row.lock_version, name: row.name, relationship: row.relationship,
          birthday: row.birthday, has_phone: row.phone.present?, phone_tail: phone_tail(row.phone), profile: details }
      end

      def phone_tail(number)
        number.last(4) if number.to_s.match?(/\A1[0-9]{10}\z/)
      end

      def valid_submission?(body, form, names, previous)
        fields = action_name == "update" ? %w[patient_form version replace_self] : %w[patient_form same_name replace_self]
        return false if request.query_parameters.any? || (body.keys - fields).any?
        return false unless form.is_a?(Hash) && (form.keys - %w[name relationship birthday phone profile]).empty?
        if body.key?("same_name")
          return false unless names.is_a?(Array) && names.present? && names.all? { |id| id.is_a?(Integer) && id.positive? }
        end
        return true unless body.key?("replace_self")

        form["relationship"] == "本人" && previous.is_a?(Array) && previous.length == 2 &&
          previous.all?(Integer) && previous.first.positive? && previous.last >= 0
      end

      # 选择对象不读取证件或照护资料。关系仍无法区分同名档案时，才依次给出出生年份、电话尾号。
      def patient_choices
        rows = Patient.active.where(user: @user).order(:id).select(
          :id, :lock_version, :name, :relationship,
          "EXTRACT(YEAR FROM birthday)::integer AS birth_year",
          "CASE WHEN phone ~ '^1[0-9]{10}$' THEN RIGHT(phone, 4) END AS phone_tail"
        )
        relations = rows.map { |row| [ row.name, row.relationship ] }.tally
        years = rows.map { |row| [ row.name, row.relationship, row.birth_year ] }.tally

        rows.map do |row|
          { id: row.id, version: row.lock_version, name: row.name, relationship: row.relationship,
            year: (row.birth_year if relations[[ row.name, row.relationship ]] > 1),
            phone_tail: (row.phone_tail if years[[ row.name, row.relationship, row.birth_year ]] > 1) }
        end
      end
    end
  end
end
