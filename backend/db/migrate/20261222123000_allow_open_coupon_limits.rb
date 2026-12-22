class AllowOpenCouponLimits < ActiveRecord::Migration[8.1]
  def up
    replace_constraint("(stock IS NULL OR stock > 0) AND (per_user IS NULL OR per_user > 0)")
  end

  def down
    if select_value("SELECT 1 FROM marketing_offers WHERE kind = 'coupon' AND (stock IS NULL OR per_user IS NULL) LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "请先核对未限制数量的发券活动"
    end

    replace_constraint("stock IS NOT NULL AND stock > 0 AND per_user IS NOT NULL AND per_user > 0")
  end

  private

  def replace_constraint(limits)
    remove_check_constraint :marketing_offers, name: "valid_offer"
    add_check_constraint :marketing_offers, <<~SQL, name: "valid_offer"
      (kind = 'coupon' AND #{limits})
      OR (kind = 'plan' AND (stock IS NULL OR stock >= 0) AND (per_user IS NULL OR per_user > 0))
    SQL
  end
end
