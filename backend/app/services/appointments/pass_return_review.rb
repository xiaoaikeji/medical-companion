module Appointments
  class PassReturnReview < BenefitReview
    # Take the same administrator locks as the marketing and membership writers
    # before entering the order scope. Never upgrade competing shared locks.
    def self.locked(admin, id, number, decision, &block)
      raise Patients::Denied unless admin.is_a?(Admin) && admin.persisted?
      raise Catalog::Error, "请核对退次办理方式" unless decision.in?(%w[approve reject])
      Order.transaction(requires_new: true) do
        Admin.lock.find(admin.id)
        PeizhenMemberships.lock_grant(admin)
        super
      end
    rescue Marketing::Denied, Memberships::Denied
      raise Patients::Denied
    rescue Marketing::Error, Memberships::Error
      raise Catalog::Error, "原卡或会员进度已变化，请重新核实"
    end

    def self.with_order(orders, number, &block) = PassRefundBindings.review(orders, number, &block)
    private_class_method :locked, :with_order

    def request_class = PassReturn

    def preview(changes)
      raise Catalog::Error, "请核对退次选项" unless changes.is_a?(Hash) && (changes.keys - [ "choice" ]).empty?
      original = PassReturnPlan.new(@order)
      basis = original.facts
      @entry = original.entry
      unless basis.slice("card_id", "entry_id", "bucket", "progress", "evidence", "gift") ==
          @item.slice("card_id", "entry_id", "bucket", "progress", "evidence", "gift")
        raise Catalog::Error, "原核销凭证已变化，请核对申请"
      end
      Marketing.authorize!("plan", @actor, :refund, [ @order.user_id ])
      level = level_plan(basis.fetch("progress"))
      basis["level"] = level if level
      state = { "原卡和可用次数" => basis.except("level", "version"), "会员资格或进度" => level,
        "原单及申请" => [ @order.lock_version, @item ] }
      proof = [ @actor.id, @order.id, @item["number"], @decision, state.transform_values { |facts| Checkout.fingerprint(facts.to_json) } ]
      RefundReview::Quote.new(basis, {}, {}, verifier.generate(proof))
    end

    def decide!(ticket, changes, note)
      quote = preview(changes)
      verify_ticket!(quote, ticket)
      reject = @decision == "reject"
      level = quote.basis["level"]
      if level && !reject
        selection = changes.fetch("choice", "recommended")
        raise Catalog::Error, "请核实本次会员处理方式" unless level.fetch("options").key?(selection)
        choice, target = selection.split(":", 2)
      elsif changes.any?
        raise Catalog::Error, "本次不调整会员资格"
      end
      reason = reject || (choice && choice != "recommended") || note.present? ? Change.note(note) : "按原核销及系统建议退次"
      sealed = RefundReview.note_cipher.encrypt_and_sign(reason, purpose: PassReturn.purpose(@order, @item, "review_note"))
      @item.merge!("reviewer_id" => @actor.id, "reviewed_at" => Time.current.iso8601(6), "review_note" => sealed, "review" => quote.basis)
      if reject
        @item["status"] = "rejected"
      else
        @item["approval"] = { "units" => 1, "choice" => choice, "target" => target, "selection" => selection }.compact
        apply!(level)
        @item["status"] = "succeeded"
      end
      PassReturn.save!(@order, @item, @actor, reject ? "rejected" : "approved")
      @item
    end

    def authorized?(order, entry, actor)
      @decision == "approve" && @actor == actor && @entry == entry && @order == order && @item["approval"].present? &&
        @order.lock_version == order.lock_version && order.pass_returns.last&.dig("number") == @item["number"]
    end

    def review_progress!(account, refund)
      proposal = account.suggestion(account.records.find_by!(number: refund))
      raise Memberships::Conflict unless proposal == @item.dig("review", "level", "proposal")
      plan = @item.fetch("approval")
      account.review!(number: refund, expected: proposal, choice: plan["choice"], target: plan["target"], reason: "原预约单独退次，详见原单审核")
    end

    private

    def verifier = Rails.application.message_verifier("appointment-pass-return-review")

    def level_plan(progress)
      number = "use.#{@entry.id}"
      record = MembershipRecord.lock.find_by(user_id: @order.user_id, number: number)
      return if !progress && !record
      unless progress && Memberships.enabled? && Memberships.policy == PeizhenMemberships && record&.kind == "redemption" &&
          record.state == "completed" && record.cents.zero? && record.data["appid"] == @order.source["appid"] &&
          !record.refunds.where.not(state: %w[failed rejected]).exists?
        raise Catalog::Error, "会员计次凭证缺失、已退或在途，请先核实"
      end
      Memberships.authorize!(@actor, :review, @order.user)
      Memberships::Rules.current(lock: true)
      account = Memberships::Account.read(@order.user)
      if account.current["source"] == "paid"
        purchase = account.records.lock.find_by(number: account.current["purchase"], kind: "purchase", state: "active")
        raise Catalog::Error, "请核对当前付费资格" unless purchase && purchase.data["target"] == account.current["level"]
      end
      before = account.progress
      after, evidence = ServiceRefundLevel.new(@order, {}, nil).pass_projection(account)
      raise Memberships::Conflict unless after["count"].positive?
      after["count"] -= 1
      proposal = account.progress_suggestion(after, before)
      rules, current = account.rules, account.level
      proposed = rules.level(proposal["target"])
      actual = account.progress_suggestion(before.merge("count" => before["count"] - 1), before)
      label = actual["target"] == proposed["code"] ? "按建议" : "按合并建议"
      options = { "recommended" => "#{label} · #{proposed["name"]}" }
      unless account.current["source"].in?(%w[paid basic])
        options["keep"] = "保留 · #{current['name']}"
        ([ rules.basic ] + rules.levels).each do |item|
          next unless item["enabled"] && item["rank"] < current["rank"]
          options["manual:#{item['code']}"] = "指定 · #{item['name']}"
        end
      end
      { "name" => current["name"], "before" => before, "proposal" => proposal, "evidence" => evidence, "options" => options,
        "eligible" => rules.level(proposal["eligible"])["name"], "suggested" => proposed["name"], "record_id" => record.id,
        "current_target" => (rules.level(actual["target"])["name"] if actual["target"] != proposed["code"]) }
    end

    def apply!(level)
      event = Marketing::Passes.return_use!(entry: @entry, actor: @actor, review_actor: (@actor if level),
        reason: "原预约核准退次", review: self)
      applied = { "event_id" => event.id, "remaining" => @entry.pass_card.reload.remaining.fetch(@entry.bucket) }
      raise Marketing::Pending unless applied["remaining"] == @item.dig("review", "remaining") + 1
      if level
        account = Memberships::Account.read(@order.user)
        refund = account.records.find_by!(number: "undo.#{@entry.id}", parent_id: level["record_id"], state: "success")
        applied.merge!("offset_id" => refund.id, "count" => account.progress["count"], "level" => account.level["name"],
          "review" => refund.data["follow_up"] ? "stale" : @item.dig("approval", "choice"))
        raise Memberships::Conflict unless applied["count"] == level.dig("before", "count") - 1
      end
      @item["applied"] = applied
    end
  end
end
