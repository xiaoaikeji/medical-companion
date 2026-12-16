module Admins
  module ExportSelection
    INVALID = "请重新勾选当前筛选范围内的记录"
    MODES = { "all" => "按当前筛选导出全部", "selected" => "仅导出已选" }.freeze

    private

    def export_mode
      mode = params[:export_scope] || "all"
      mode if MODES.key?(mode)
    end

    def export_selection(scope, max_selected: nil)
      return scope if export_mode == "all"

      submitted = params[:selected_ids]
      return unless export_mode == "selected" && submitted.is_a?(Array) && submitted.any?
      return if max_selected && submitted.size > max_selected
      return unless submitted.all? { |id| id.is_a?(String) && /\A[1-9]\d{0,18}\z/.match?(id) && id.to_i < 2**63 }

      ids = submitted.map(&:to_i).uniq
      records = scope.where(id: ids).to_a
      records if records.size == ids.size
    end
  end
end
