# Set a receiver inside Rails.application.config.to_prepare when connecting an order model.
# It implements with_payment(number). The optional read-only financial_records(kind:, admin:)
# returns an authorized ActiveRecord::Relation with the columns exercised in financial_records_test.
Rails.application.config.x.payments.receiver = nil
