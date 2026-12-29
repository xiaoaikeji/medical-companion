class AccountCancellationCheck
  module Benefits
    private

    def benefit_summary
      data = %i[coupons held_coupons points available_points held_points cards remaining_units paid_memberships].index_with(nil)
      inspect_group(:benefits_unknown) { data.merge!(coupons) }
      inspect_group(:benefits_unknown) { data.merge!(points) }
      inspect_group(:benefits_unknown) { data.merge!(passes) }
      inspect_group(:benefits_unknown) { data[:paid_memberships] = memberships }
      data
    end

    def coupons
      rows = Coupon.where(user_id: @user.id)
      free = rows.where(state: "available").where("expires_at > ?", @now).count
      held = rows.where(state: "held").count
      issue(:free_coupons, :needs_waiver, count: free)
      issue(:coupon_held, count: held)
      { coupons: free, held_coupons: held }
    end

    def points
      raise Uncertain unless Points.enabled?
      # The ledger is replayed without clearing due lots or releasing a hold.
      book = Points::Book.new(@user, now: @now)
      raise Uncertain unless PointEntry.where(user_id: @user.id).sum(:points) == book.balance
      issue(:negative_points, :review) if book.net.negative?
      issue(:positive_points, :needs_waiver) if book.available.positive?
      issue(:points_held) if book.held.positive?
      { points: book.net, available_points: book.available, held_points: book.held }
    end

    def passes
      purchases = PassPurchase.where(user_id: @user.id)
      purchases.preload(:pass_card).find_each do |row|
        issue(:purchase_pending) if row.state == "reserved"
        if !row.state.in?(%w[reserved closed paid refunded retired]) || payment_issue?(row) ||
            (row.state == "paid" && row.pass_card.nil?)
          issue(:purchase_review, :review)
        end
        check_refunds(row)
      end

      cards = units = 0
      PassCard.where(holder_id: @user.id).preload(:pass_purchase, :pass_entries).find_each do |card|
        purchase = card.pass_purchase
        raise Uncertain unless purchase && purchase.state.in?(%w[paid refunded retired]) && purchase.snapshot.is_a?(Hash) &&
          purchase.refund_items.is_a?(Array) && purchase.refund_items.all?(Hash) && card.groups.is_a?(Hash) && card.groups.any? &&
          card.groups.values.all? { |group| group.is_a?(Hash) && amount!(group.fetch("units")).positive? }
        raise Uncertain unless card.pass_entries.all? do |entry|
          entry.state.in?(%w[held confirmed returned closed failed]) && card.groups.key?(entry.bucket)
        end
        raise Uncertain if card.gift_key.present? && !card.gift_until
        left = card.remaining.values.sum { |n| amount!(n) }
        state = card.status(@now)
        issue(:pass_held) if card.pass_entries.any? { |entry| entry.state == "held" } || state.in?(%w[held gifting])
        # Passing the activation deadline does not settle a remaining paid
        # share. The purchase may still require manual after-sales review.
        next if state.in?(%w[refunded exhausted]) || left.zero?
        cards += 1
        units += left
      end
      issue(:remaining_pass, :review, count: cards)
      { cards: cards, remaining_units: amount!(units) }
    end

    def memberships
      records = MembershipRecord.where(user_id: @user.id)
      active = 0
      fee_receipts = {}
      records.where(kind: "purchase").find_each do |row|
        case row.state
        when "created", "paying" then issue(:purchase_pending)
        when "active" then active += 1
        when "ended", "closed" # No open purchase entitlement.
        else issue(:purchase_review, :review)
        end
        issue(:purchase_review, :review) if payment_issue?(row)
        check_refunds(row)
        if row.fee_purchase? && row.refund_items.any?
          MembershipFees::Plan.new(row, nil).verify_history!
          fee_receipts[row.id] = row.refund_items.pluck("refund_no")
        end
      end
      # Legacy membership adjustments can be pending without a cash refund.
      records.where(kind: "refund").find_each do |row|
        next if row.data["follow_up"].blank? && row.state.in?(%w[success rejected])
        next if row.data["follow_up"].blank? && fee_receipts.fetch(row.parent_id, []).include?(row.number)
        if row.state.in?(%w[pending approved])
          issue(:refund_pending)
        else
          issue(:refund_review, :review)
        end
      end
      qualification = MembershipEvent.where(user_id: @user.id).where.not(qualification: nil).order(id: :desc).pick(:qualification)
      if qualification && (!qualification.is_a?(Hash) ||
          (qualification["source"] == "paid" && !records.exists?(kind: "purchase", state: "active", number: qualification["purchase"])))
        raise Uncertain
      end
      issue(:paid_membership, :review, count: active)
      active
    end

    def payment_issue?(row)
      payment = row.payment
      raise Uncertain unless payment.is_a?(Hash)
      return true if payment["issue"].present? || payment["prepay_outcome"] == "unknown"
      return false unless row.is_a?(PassPurchase) && row.state == "reserved" && payment["prepay_attempted"] && payment["prepay_outcome"] != "rejected"
      deadline = row.snapshot["payment_deadline"]
      payment["closing"] || !deadline.is_a?(String) || Time.iso8601(deadline) <= @now
    end
  end
end
