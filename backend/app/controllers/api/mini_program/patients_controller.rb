module Api
  module MiniProgram
    class PatientsController < BaseController
      wrap_parameters false

      def index
        if request.query_parameters.any? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "家庭档案列表不接受查询条件")
        end

        items = with_current_user { patient_choices }
        render json: { items: items }
      end

      private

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
