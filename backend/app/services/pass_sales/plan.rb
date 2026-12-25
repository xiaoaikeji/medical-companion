module PassSales
  # Rebuild the pre-request share balance from the original groups. The
  # applicant's own hold counts once, even when approval expands to all groups.
  class Plan
    ACTIONS = { "keep" => "仅退现金", "void" => "整卡退出", "revoke_groups" => "指定组退次" }.freeze
    STATES = Appointments::ServiceRefundReview::RESULTS.merge("requested" => "待审核").freeze
    OPEN = Appointments::RefundBalance::OPEN
    attr_reader :card

    def initialize(order, current = nil)
      @order, @card, @item = order, order.pass_card, current
      @others = order.refund_items.excluding(current)
      @pending = @others.select { |i| OPEN.include?(i["status"]) }
      @reserved = @pending.sum { |i| i.fetch("amount_cents", 0) }
      @maximum = order.paid.to_i - order.refunded - @reserved
    end

    def verify!
      buyer, app = @order.user, App.wechat_mini_programs.lock("FOR SHARE").find(@order.app_id)
      error = "请核实购卡预留、到账及发卡凭证"
      raise Catalog::Error, error unless Marketing.plans == PeizhenMarketing && @card && @order.paid_at &&
        (@order.state.in?(%w[paid retired]) || (@order.state == "refunded" && @item&.dig("status") == "succeeded")) && @order.paid.is_a?(Integer) && @order.paid >= 0 && @order.paid == @order.payable &&
        @order.paid == @order.snapshot.fetch("price") - @order.snapshot["discount"].to_i - @order.snapshot["offset"].to_i
      PeizhenCheckout.verify!(buyer, app)
      events = @order.marketing_events.where(kind: "plan", number: @order.number, user: buyer)
      settled = events.find_by!(action: "settle", pass_card: card)
      raise Catalog::Error, error unless events.exists?(action: "reserve", app: app) &&
        settled.facts.values_at("outcome", "id", "cents") == [ "paid", @order.id, @order.paid ]
      if @order.paid.positive?
        payment = @order.payment
        payer = UserApp.for_app(app).lock("FOR SHARE").find_by(id: payment["identity_id"], user: buyer, status: "active")
        unless payer && payment.values_at("app_id", "appid", "payer_id", "paid_cents", "verified", "issue") ==
            [ app.id, app.appid, payer.openid, @order.paid, true, nil ] && payment["prepay_attempted"] &&
            @order.payment_no&.match?(Payments::NUMBER) && payment["transaction_no"]&.match?(Payments::PROVIDER_NUMBER) &&
            payment["trade_state"] == "SUCCESS" && payment["channel"] == "wechat" && payment["version"].in?(%w[v2 v3]) &&
            payment["config_ref"].present? && payment["mch_id"].present? && Time.iso8601(payment.fetch("paid_at")) == @order.paid_at &&
            !Order.exists?(payment_no: @order.payment_no)
          raise Catalog::Error, "缺少可核验的原交易或实付不符，请核实购卡收款"
        end
      elsif @order.payment_no || @order.payment.present? || !(settled.result["spend"] || @order.snapshot["coupon_id"])
        raise Catalog::Error, "零实付仅核实实际消耗的积分或优惠券"
      end
      if card.holder_id != buyer.id
        event = card.marketing_events.find_by!(kind: "plan", action: "receive", user_id: card.holder_id)
        raise Catalog::Error, error unless event.facts["owner"] == buyer.id &&
          card.marketing_events.exists?(kind: "plan", action: "gift", number: event.number, user: buyer)
      end
      raise Catalog::Error, "请先撤回待领取的赠卡" if card.gifting?
      @entries = card.pass_entries.lock.order(:id).to_a
      if @order.paid.positive? && @order.refund_items.any?
        numbers = @order.refund_items.map { |entry| [ { refund_no: entry["refund_no"] } ].to_json }
        if PassPurchase.where.not(id: @order.id).where("refund->'items' @> ANY(ARRAY[:keys]::jsonb[])", keys: numbers).exists? ||
            Order.where("refund->'items' @> ANY(ARRAY[:keys]::jsonb[]) OR details#>'{refund,items}' @> ANY(ARRAY[:keys]::jsonb[])", keys: numbers).exists?
          raise Catalog::Error, "退款单号归属不符，请核对原单"
        end
      end
      verify_history!
      self
    rescue ActiveRecord::RecordNotFound, KeyError, ArgumentError, TypeError
      raise Catalog::Error, "请核实购卡、赠卡、用卡及退款凭证"
    end

    def quote(action, counts, requested, amount: nil)
      verify!
      if @order.paid.zero?
        raise Catalog::Error, "零实付只办理整卡权益退出" unless action == "void" && !requested && @pending.empty? && @order.state == "paid"
      else
        raise Catalog::Error, "本次没有可退实付" unless @maximum.positive?
        raise Catalog::Error, "请核实申请额" if requested && !(requested.is_a?(Integer) && requested.between?(1, 999_999_999_999))
      end
      raise Catalog::Error, "请核对退卡方式" unless %w[void keep revoke_groups].include?(action) && counts.is_a?(Hash)
      raise Catalog::Error, "请先处理整卡退出" if @pending.any? { |i| i["card_action"] == "void" }
      raise Catalog::Error, "已作废卡仅可补退现金差额" if @order.state == "retired" && action != "keep"
      raise Catalog::Error, "请先处理原预约的退次申请" if appointments.where("details#>>'{redemption,state}' = 'requested'").exists?

      left = card.groups.transform_values { |group| group.fetch("units") }
      entries = @entries.reject { |row| @item&.fetch("entry_ids")&.include?(row.id) }
      entries.each { |e| left[e.bucket] -= e.units if e.state.in?(%w[held confirmed]) }
      raise Catalog::Error, "请核实各组剩余次数" if left.values.any?(&:negative?)
      used = entries.any? { |row| row.kind == "use" && row.state.in?(%w[confirmed returned]) }
      occupied = entries.any? { |row| row.kind == "use" && row.state == "held" }
      if action == "revoke_groups"
        raise Catalog::Error, "请选择可退组及次数" if counts.empty? || counts.any? { |k, n| !n.is_a?(Integer) || !n.between?(1, left.fetch(k, 0)) }
      elsif counts.any?
        raise Catalog::Error, "仅指定组退次时可填写次数"
      end
      due = @order.paid - @order.refunded
      # A requested amount reserves cash, it does not choose the shares.
      # An explicit exit freezes immediately. A proposed final payment must
      # clear all remaining shares before approval, even for a group claim.
      if @order.state == "paid" && (action == "void" || (amount == due && @maximum == due))
        if occupied || @pending.any? || appointments.where.not(status: %w[completed cancelled]).exists?
          raise Catalog::Error, "整卡退出或退清前请先核清预约、占用及在途退款"
        end
        action = "void"
        counts = left.select { |_, n| n.positive? }
      end
      deadline = card.expires_at || card.activate_by
      if (card.activated_at && !card.expires_at) || (!card.activated_at && (@order.snapshot["activation"] != "first" ||
          card.expires_at || (@order.snapshot["activate_days"] && !card.activate_by)))
        raise Catalog::Error, "请核实购卡生效和截止时间"
      end
      expired = deadline && deadline <= Time.current
      whole = action == "void" && !expired && !used && left == card.groups.transform_values { |group| group["units"] }
      reference, missing, prior = reference_for(counts, whole)
      suggested = [ reference, requested, @maximum ].compact.min if reference&.positive?
      { "cash" => { "paid_cents" => @order.paid, "refunded_cents" => @order.refunded, "reserved_cents" => @reserved,
          "requested_cents" => requested, "ceiling_cents" => @maximum, "reference_cents" => reference,
          "previous_reference" => prior, "suggested_cents" => suggested },
        "card" => { "id" => card.id, "holder" => card.holder_id, "remaining" => left, "used" => used, "occupied" => occupied,
          "expired" => !!expired, "deadline" => deadline&.iso8601(6), "missing" => missing, "whole" => whole,
          "action" => action, "counts" => counts, "state" => @order.state },
        "uncertain" => @others.any? { |i| i["issue"] || i["follow_up"].present? || i["status"].in?(%w[approved processing unknown]) },
        "source" => Appointments::Checkout.fingerprint([ @order.snapshot, @order.payment, @order.app_id, @order.paid_at ].to_json) }
    end

    def self.lock_shares!(order, item, selected)
      card = order.pass_card
      counts = selected.fetch("counts")
      existing = card.pass_entries.where(id: item["entry_ids"]).order(:id).to_a
      return if item["card_action"] == selected["action"] && existing.to_h { |e| [ e.bucket, e.units ] } == counts
      existing.each { |e| e.update!(state: "closed") }
      item["card_action"] = selected["action"]
      item["revoked_benefits"] = counts.map { |key, n| { "key" => key, "count" => n } }
      item["entry_ids"] = counts.map.with_index do |(key, n), i|
        card.pass_entries.create!(user: order.user, number: "#{item.fetch("refund_no")}.#{order.lock_version}.#{i}",
          bucket: key, kind: "refund", units: n, state: "held").id
      end
    end

    private

    def appointments
      Order.appointments.where("checkout->>'card_id' = ?", card.id.to_s)
    end

    def verify_history!
      rows = @order.refund_items
      held = @entries.select { |e| e.kind == "refund" && e.state == "held" }
      successful = rows.select { |r| r["status"] == "succeeded" }
      @order.pending_refunds.each do |r|
        shares = held.select { |e| r["entry_ids"].include?(e.id) }
        unless shares.all? { |e| e.user_id == @order.user_id && e.number.start_with?("#{r['refund_no']}.") } &&
            shares.to_h { |e| [ e.bucket, e.units ] } == r.fetch("revoked_benefits").to_h { |v| [ v.fetch("key"), v.fetch("count") ] }
          raise Catalog::Error, "请核实原卡锁定份额"
        end
      end
      unless rows.pluck("refund_no").uniq.size == rows.size && rows.all? { |r| r["applicant_id"] == @order.user_id &&
          r["payment_no"] == @order.payment_no && r["transaction_no"] == @order.payment["transaction_no"] &&
          (@order.paid.zero? ? r["kind"] == "pass_benefit" : r["kind"] == "pass" && r["amount_cents"].is_a?(Integer) && r["amount_cents"].positive?) } &&
          held.map(&:id) == @order.pending_refunds.flat_map { |i| i.fetch("entry_ids") }.sort &&
          @entries.select { |e| e.kind == "refund" && e.state == "confirmed" }.map(&:id) == successful.flat_map { |r| r.fetch("entry_ids") }.sort &&
          successful.sum { |i| i.fetch("amount_cents", 0) } == @order.refunded &&
          @order.pending_refunds.sum { |i| i.fetch("amount_cents", 0) } + @order.refunded <= @order.paid
        raise Catalog::Error, "原卡退款份额或在途金额不符，请核实"
      end
    end

    def reference_for(counts, whole)
      return [ nil, [], nil ] if @order.paid.zero?
      return [ @order.paid - @order.refunded, [], 0 ] if whole
      groups = card.groups
      if @order.snapshot["unequal"] || groups.values.any? { |g| g["reference_cents"] }
        missing = groups.values.reject { |g| g["reference_cents"].to_i.positive? }.pluck("title")
        return [ nil, missing, nil ] if missing.any?
      end
      weights = groups.transform_values { |group| group.fetch("reference_cents", 1) }
      total = groups.sum { |key, g| weights.fetch(key) * g.fetch("units") }
      prior = @entries.sum { |e| e.kind == "refund" && e.state == "confirmed" ? weights.fetch(e.bucket) * e.units : 0 }
      share = ->(part) { Rational(@order.paid * part, total).round }
      delta = counts.sum { |k, n| weights.fetch(k) * n }
      [ delta.positive? ? share.call(prior + delta) - share.call(prior) : nil, [], share.call(prior) ]
    end
  end
end
