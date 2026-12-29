module Admins
  module FinancialRecordsHelper
    def review_amounts(cash)
      { "原实付" => cash.fetch("paid_cents"), "累计已退" => cash.fetch("refunded_cents"),
        "其他申请占用" => cash.fetch("reserved_cents"), "可退上限" => cash.fetch("ceiling_cents") }
        .transform_values { |value| financial_amount(value, fallback: "待确定") }
    end

    # Same list-text control as the other compact cells, without adding any
    # whitespace to the exact financial value or currency unit.
    def financial_list_amount(text)
      tag.span text, class: "d-inline-block mw-100 text-truncate align-middle", tabindex: 0, title: text,
        data: { list_text: true, bs_toggle: "tooltip", bs_placement: "top", bs_trigger: "hover focus click" }
    end

    def financial_amount(cents, unit: true, fallback: "—")
      Yuan.format(cents, unit: unit) || fallback
    end
  end
end
