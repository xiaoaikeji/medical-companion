module Admins::TakersHelper
  def taker_badge(record)
    tone = %w[warning success danger secondary info].fetch(record.status)
    tag.span(record.status_label, class: "badge bg-#{tone}-lt")
  end

  def qualification_badge(item)
    result = item.result
    tone = case result
    when "审核通过", "免审通过" then "success"
    when "待审核", "待补核" then "warning"
    when "已驳回", "已到期" then "danger"
    else "secondary"
    end
    tag.span(result, class: "badge bg-#{tone}-lt")
  end

  def taker_phone(record)
    number = record.phone
    number.length > 7 ? "#{number.first(3)}****#{number.last(4)}" : "****"
  end

  def taker_label(form, field, required: false, help: nil)
    text = TakerChange::FIELDS.fetch(field.to_s)
    tag.div(class: "d-flex align-items-center gap-1 mb-2") do
      safe_join([ form.label(field, text, class: class_names("form-label mb-0", required: required)),
        (render("admins/shared/field_help", text: help, label: "查看#{text}说明") if help) ])
    end
  end
end
