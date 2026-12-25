module Admins
  module FinancialRecordsHelper
    def review_amounts(cash)
      { "原实付" => cash.fetch("paid_cents"), "累计已退" => cash.fetch("refunded_cents"),
        "其他申请占用" => cash.fetch("reserved_cents"), "可退上限" => cash.fetch("ceiling_cents") }
        .transform_values { |value| financial_amount(value, fallback: "待确定") }
    end

    def financial_amount(cents, unit: true, fallback: "—")
      Yuan.format(cents, unit: unit) || fallback
    end
  end
end
