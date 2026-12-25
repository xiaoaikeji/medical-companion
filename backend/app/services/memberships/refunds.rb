module Memberships
  module Refunds
    def evidence(acquisition = latest&.id)
      summary = { "discount" => 0, "confirmed" => [], "partial" => [], "pending" => [], "missing" => [] }
      records.where(kind: "service").includes(:refunds).each do |order|
        snapshot = order.data["snapshot"]
        unless snapshot
          summary["missing"] << order.number
          next
        end
        next unless acquisition && snapshot["acquisition"] == acquisition && snapshot["discount"].positive?

        refunded = order.refunds.select { |r| r.state == "success" }.sum(&:cents)
        next if refunded >= order.cents

        if order.refunds.any? { |r| r.state.in?(%w[pending approved]) }
          summary["pending"] << order.number
        elsif refunded.positive?
          summary["partial"] << [ order.number, snapshot["discount"], refunded ]
        else
          summary["confirmed"] << order.number
          summary["discount"] += snapshot["discount"]
        end
      end
      summary
    end

    def request_refund!(number:, original:, cents:, intent: "progress")
      amount!(cents)
      once("request", number, { "original" => original, "cents" => cents, "intent" => intent }) do
        order = records.find_by!(number: original)
        raise Denied if order.fee_purchase?
        raise Error, "超过本单可退金额" if cents > order.available

        if order.kind == "purchase"
          check_purchase!(order, intent, cents)
        else
          raise Error, "请核对原单" unless order.state == "completed" && intent == "progress"
          if order.kind == "redemption"
            raise Conflict, "该次核销已退或在途" if order.refunds.where.not(state: %w[failed rejected]).exists?
          elsif cents.zero?
            raise Error, "退款金额必须为正"
          end
        end
        row = records.create!(number: number, kind: "refund", parent: order, state: "pending",
          cents: cents, data: { "intent" => intent })
        row.update!(data: row.data.merge("proposal" => suggestion(row)))
        nil
      end
    end

    def suggestion(row)
      raise Denied unless row.user_id == user.id && row.kind == "refund"

      totals = progress(pending: row.state != "success")
      if row.state != "success" && row.parent.kind == "redemption" && Memberships.policy.respond_to?(:pending_redemption)
        totals = Memberships.policy.pending_redemption(self, row.parent) || totals
      end
      progress_suggestion(totals, progress(exclude: row.id), purchase: row.parent.kind == "purchase")
    end

    def progress_suggestion(totals, prior, purchase: false)
      eligible = rules.eligible(totals)
      threshold = level[rules.basis]
      reduced = totals[rules.basis] < prior[rules.basis]
      at_risk = reduced && current["source"] == "auto" && (!threshold || totals[rules.basis] < threshold)
      target = at_risk && eligible["rank"] < level["rank"] ? eligible : level
      { "revision" => revision, "progress" => totals, "basis" => rules.basis, "threshold" => threshold,
        "target" => target["code"], "source" => current["source"], "eligible" => eligible["code"],
        "review" => purchase || at_risk || (reduced && current["source"].in?(%w[gift manual])) }
    end

    # A decision reserves no extra cash. Confirmed results alone change the facts.
    def review!(number:, expected:, choice:, reason:, target: nil, approved_cents: nil)
      ensure_writer!
      raise Denied unless @action == :review && actor

      row = records.find_by!(number: number, kind: "refund")
      raise Denied if row.parent.fee_purchase?
      late = row.state == "success" && row.data["follow_up"]
      raise Conflict, "此单已处理，请刷新" unless row.state == "pending" || late
      proposal = suggestion(row)
      raise Conflict, "资格或进度已变，请重新复核" unless expected == proposal

      purchase = row.parent.kind == "purchase"
      choices = purchase ? %w[approve reject] : %w[keep recommended manual reject]
      raise Error, "请核对处理方式" unless choice.in?(choices) && !(late && choice == "reject")
      if choice == "manual"
        item = rules.level(target)
        raise Error, "请核对建议等级" unless item["enabled"] && item["rank"] <= level["rank"] && current["source"] != "paid"
      else
        target = nil
      end
      reason = "按系统建议复核" if choice == "recommended" && reason.blank?
      if approved_cents
        amount!(approved_cents)
        unless purchase && choice == "approve" && approved_cents.positive? && approved_cents <= row.cents
          raise Error, "请核对本次批准的会费退款金额"
        end
      end
      facts = { "choice" => choice, "reason" => Memberships.reason!(reason), "target" => target,
        "requested" => row.cents, "approved" => approved_cents || row.cents }
      # A second decision after a stale in-flight review has a distinct audit identity.
      key = late ? "follow_up:#{number}" : "review:#{number}"
      before = current
      decision = facts.merge("reviewer" => actor.id, "at" => Time.current.iso8601(6), "proposal" => proposal)
      data = row.data.merge((late ? "resolution" : "decision") => decision)
      state = choice == "reject" ? "rejected" : "approved"
      result = late ? decision_result(decision) : nil
      row.update!(cents: approved_cents || row.cents, state: late ? "success" : state, data: data.merge("follow_up" => false))
      record_event!("review", key, { "input" => facts }, result, number, before)
    end

    def resolve_refund!(number:, outcome:, cents:)
      amount!(cents)
      raise Conflict, "退款结果不明，请核对原单" unless outcome.in?(%w[success failed])

      once("refund", number, { "outcome" => outcome, "cents" => cents }) do
        row = records.find_by!(number: number, kind: "refund")
        parent = row.parent
        raise Denied unless parent.user_id == user.id && !parent.fee_purchase?
        raise Conflict, "请核实审核和退款状态" unless row.state.in?(%w[pending approved])
        if outcome == "failed"
          raise Error, "失败时不能登记退款" unless cents.zero?

          row.update!(state: "failed")
          next
        end
        if parent.kind.in?(%w[purchase redemption]) && row.state != "approved"
          raise Denied, "请先完成本单审核"
        end
        unless cents <= row.cents && (cents.positive? || row.cents.zero?)
          raise Conflict, "实际退款与本单申请不符，请核账"
        end
        row.update!(state: "success", cents: cents)
        next end_purchase(row) if parent.kind == "purchase"

        promoted = promotion
        next promoted if promoted

        decision = row.data["decision"]
        actual = suggestion(row)
        if decision && decision["proposal"]["revision"] == revision && (decision["proposal"] == actual ||
            (parent.kind == "redemption" && Memberships.policy.respond_to?(:redemption_decision_applies?) &&
              Memberships.policy.redemption_decision_applies?(parent, decision, actual)))
          next decision_result(decision)
        end
        row.update!(data: row.data.merge("follow_up" => actual["review"], "stale" => decision.present?, "actual" => actual))
        nil
      end
    end

    private

    def check_purchase!(order, intent, cents)
      raise Error, "请选择退会或仅退差额" unless intent.in?(%w[end retain])
      raise Conflict, "购买单尚未结清" unless order.state.in?(%w[active ended reconcile])
      raise Conflict, "请先处理原单在途退款" if order.refunds.where(state: %w[pending approved]).exists?
      if cents.zero? && !(order.active_purchase? && order.data["covered"] && intent == "end")
        raise Error, "仅零差额资格可无现金撤销"
      end
      if intent == "retain" && (!order.active_purchase? || cents >= order.net)
        raise Error, "保留资格须仍有本单实付"
      end
      dependents = records.where(kind: "purchase", state: %w[active paying created])
      if dependents.any? { |candidate| candidate.data.dig("previous", "purchase") == order.number }
        raise Conflict, "请先处理依赖此资格的后续购买"
      end
    end

    def end_purchase(row)
      order = row.parent
      return if row.data["intent"] == "retain"
      return if order.state == "ended"

      order.update!(state: "ended")
      return unless current["purchase"] == order.number

      previous = order.data.fetch("previous")
      if previous["purchase"] && !records.find_by(number: previous["purchase"])&.active_purchase?
        raise Conflict, "原购买资格已失效，请核对关联单"
      end
      promotion(previous) || previous
    end

    def decision_result(decision)
      return if current["source"] == "paid" || current["source"] == "basic"

      case decision["choice"]
      when "keep"
        qualification(level, "manual")
      when "manual", "recommended"
        target = rules.level(decision["target"] || decision.dig("proposal", "target"))
        return if target == level && decision["choice"] == "recommended"

        qualification(target, target["rank"].zero? ? "basic" : "manual")
      end
    end
  end
end
