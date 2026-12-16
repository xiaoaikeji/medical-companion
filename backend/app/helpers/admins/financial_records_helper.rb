module Admins
  module FinancialRecordsHelper
    def financial_amount(cents)
      return "—" if cents.nil?

      "#{number_with_precision(cents.to_d / 100, precision: 2, strip_insignificant_zeros: true)} 元"
    end
  end
end
