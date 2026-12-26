class RecordWithdrawalTransfers < ActiveRecord::Migration[8.1]
  ACCOUNT = <<~SQL.squish.freeze
    jsonb_typeof(details->'rules') = 'object' AND length(details#>>'{account,encrypted_ref}') > 0
    AND length(details#>>'{account,channel}') > 0
  SQL

  def up
    add_column :withdrawals, :lock_version, :integer, default: 0, null: false
    add_reference :withdrawals, :reviewer, foreign_key: { to_table: :admins }
    add_reference :withdrawals, :handler, foreign_key: { to_table: :admins }
    add_column :withdrawals, :reviewed_at, :datetime
    add_column :withdrawals, :started_at, :datetime
    add_column :withdrawals, :paid_at, :datetime
    add_column :withdrawals, :transfer_no, :string
    add_column :withdrawals, :proof_digest, :string
    add_index :withdrawals, :transfer_no, unique: true
    add_index :withdrawals, :proof_digest, unique: true
    remove_check_constraint :withdrawals, name: "withdrawal_snapshot"
    add_check_constraint :withdrawals, <<~SQL.squish, name: "withdrawal_processing"
      (#{ACCOUNT} AND status IN (0,1,2,3,4,5,6)
       AND (status = 6) = (length(COALESCE(details->>'withdrawn_at','')) > 0)
       AND (status IN (1,2,3,4,5)) = (reviewer_id IS NOT NULL)
       AND (reviewer_id IS NOT NULL) = (reviewed_at IS NOT NULL)
       AND (status IN (2,4,5)) = (handler_id IS NOT NULL)
       AND (handler_id IS NOT NULL) = (started_at IS NOT NULL)
       AND (status IN (3,4)) = (length(COALESCE(details->>'reason','')) > 0)
       AND (status = 2) = (paid_at IS NOT NULL)
       AND (status = 2) = (transfer_no IS NOT NULL)
       AND (status = 2) = (proof_digest IS NOT NULL)
       AND (status = 2) = (details ? 'proof_id')
       AND (status <> 2 OR (length(trim(transfer_no)) > 0 AND length(proof_digest) = 64
            AND (details->>'proof_id')::bigint > 0 AND (details->>'net_cents')::bigint = amount - fee))) IS TRUE
    SQL
    add_index :funds, :withdrawal_id, unique: true, where: "kind IN (3,4)", name: "one_withdrawal_outcome"
    # Preserve the existing service and reservation checks unchanged.
    previous = connection.check_constraints(:funds).find { |c| c.name == "wallet_changes" }.expression
    add_check_constraint :funds, <<~SQL.squish, name: "wallet_with_transfers"
      (#{previous}) OR (kind = 4 AND amount = 0 AND frozen_change < 0 AND balance >= 0
       AND frozen_balance >= 0 AND withdrawal_id IS NOT NULL AND order_id IS NULL
       AND recovery_parts IS NULL AND original_fund_id IS NULL)
    SQL
    remove_check_constraint :funds, name: "wallet_changes"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM withdrawals WHERE status NOT IN (0,6))
       OR EXISTS (SELECT 1 FROM funds WHERE kind = 4)
       OR EXISTS (SELECT 1 FROM logs WHERE category = 'withdrawal' AND source = 'admin')")
      raise ActiveRecord::IrreversibleMigration, "请保留已办理的提现、经办记录、凭证和资金明细"
    end
    require_relative "20261226110400_add_withdrawal_reservations"
    add_check_constraint :funds, <<~SQL.squish, name: "wallet_changes"
      (order_id IS NOT NULL AND withdrawal_id IS NULL AND (#{AddWithdrawalReservations::SERVICE})) OR
      (order_id IS NULL AND withdrawal_id IS NOT NULL AND original_fund_id IS NULL AND recovery_parts IS NULL
       AND balance >= 0 AND frozen_balance >= 0 AND frozen_change = -amount AND
       ((kind = 2 AND amount < 0 AND frozen_balance >= frozen_change) OR (kind = 3 AND amount > 0 AND balance >= amount)))
    SQL
    remove_check_constraint :funds, name: "wallet_with_transfers"
    remove_index :funds, name: "one_withdrawal_outcome"
    remove_check_constraint :withdrawals, name: "withdrawal_processing"
    add_check_constraint :withdrawals, <<~SQL.squish, name: "withdrawal_snapshot"
      (#{ACCOUNT} AND ((status = 0 AND NOT details ? 'withdrawn_at') OR
        (status = 6 AND length(details->>'withdrawn_at') > 0))) IS TRUE
    SQL
    remove_reference :withdrawals, :reviewer, foreign_key: { to_table: :admins }
    remove_reference :withdrawals, :handler, foreign_key: { to_table: :admins }
    remove_columns :withdrawals, :reviewed_at, :started_at, :paid_at, :transfer_no, :proof_digest, :lock_version
  end
end
