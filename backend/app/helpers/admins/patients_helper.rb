module Admins::PatientsHelper
  def patient_name(row)
    row.surname.to_s.match?(/\A\p{L}\z/) ? "#{row.surname}＊＊" : "＊＊"
  end

  def patient_document_badge(present)
    tag.span(present ? "已保存" : "未填写", class: "badge bg-#{present ? 'success' : 'secondary'}-lt")
  end
end
