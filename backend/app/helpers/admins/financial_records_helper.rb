module Admins
  module FinancialRecordsHelper
    def financial_amount(cents, unit: true, fallback: "—")
      Yuan.format(cents, unit: unit) || fallback
    end
  end
end
