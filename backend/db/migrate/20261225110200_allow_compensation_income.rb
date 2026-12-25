class AllowCompensationIncome < ActiveRecord::Migration[8.1]
  def up
    change_kinds("IN (1, 6)")
    add_index :funds, [ :order_id, :user_id ], unique: true, where: "kind = 6", name: "compensation_once"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM funds WHERE kind = 6) OR
        EXISTS (SELECT 1 FROM orders WHERE details#>'{fulfillment,compensations}' IS NOT NULL)")
      raise ActiveRecord::IrreversibleMigration, "请保留已有的补偿申请、凭证和资金记录"
    end
    remove_index :funds, name: "compensation_once"
    change_kinds("= 1")
  end

  private

  def change_kinds(kinds)
    remove_check_constraint :funds, name: "commission_credit"
    add_check_constraint :funds, "kind #{kinds} AND amount > 0 AND frozen_change = 0 AND balance >= amount AND frozen_balance >= 0",
      name: "commission_credit"
  end
end
