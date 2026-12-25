module MembershipFees
  class Review < Appointments::BenefitReview
    def self.locked(admin, id, number, decision)
      raise Memberships::Denied unless admin.is_a?(Admin) && admin.persisted? && decision.in?(%w[approve reject retry reapply])
      Account.locked(MembershipRecord.fees.where(id: Directory.id(id)), actor: admin) do |row, account|
        item = row.refund_items.find { |r| r["refund_no"] == number }
        eligible = case decision
        when "retry" then item && item["status"] == "succeeded" && item["follow_up"].present? && !item["issue"]
        when "reapply" then item && Request.reapplicable?(row, item)
        else item && item["status"] == "requested" && !item["approval"] && !item["attempted"]
        end
        raise Catalog::Error, "申请已办理或已变化，请核对最新记录" unless eligible
        yield new(row, account, item, decision)
      end
    end
    private_class_method :locked

    def self.verify_approval!(row, item)
      actor = Memberships.authorize!(Admin.find(item.fetch("reviewer_id")), :review, row.user)
      raise Memberships::Denied unless Admins::UserAccess.new(actor).apps.exists?(row.app_id)
      flow = new(row, Account.read(row.user), item, "approve")
      quote = flow.preview(item.fetch("changes"))
      prior = item.fetch("review")
      unless !quote.basis["blocked"] && item.dig("approval", "method") == "manual" &&
          item.dig("approval", "actions") == quote.actions && Request.note(row, item, "review_note").present? &&
          prior.except("cash") == quote.basis.except("cash") &&
          prior["cash"].except("reserved_cents", "ceiling_cents", "suggested_cents") ==
            quote.basis["cash"].except("reserved_cents", "ceiling_cents", "suggested_cents")
        raise Catalog::Error, "原交易、会员或优惠已变化，请核实"
      end
    rescue Memberships::Error, ActiveRecord::RecordNotFound, KeyError
      raise Catalog::Error, "请核实经办授权和原会员购买记录"
    end

    def initialize(row, account, item, decision)
      @order, @account, @item, @decision = row, account, item, decision
      identity = UserApp.lock("FOR SHARE").find_by(id: item["identity_id"], user_id: row.user_id, status: "active")
      raise Memberships::Denied unless identity&.app&.accessible? && item["applicant_id"] == row.user_id &&
        Request.note(row, item).present? && item["payment_no"] == row.payment_no
    end

    def preview(changes)
      unless changes.is_a?(Hash) && (changes.keys - %w[amount intent]).empty? &&
          changes.values.all? { |v| v.is_a?(String) } && (@decision == "approve" || changes.empty?)
        raise Catalog::Error, "请核对本次处理方式"
      end
      if changes.key?("amount")
        raise Catalog::Error, "请按元填写正数，最多两位小数" unless changes["amount"].match?(/\A\d{1,8}(?:\.\d{1,2})?\z/)
        amount = (BigDecimal(changes["amount"]) * 100).to_i
      end
      if @decision == "approve"
        intent = changes.fetch("intent", @order.active_purchase? ? @item["intent"] : "balance")
        basis = Plan.new(@order, @account, @item).calculate(intent, @item["requested_cents"], amount: amount)
        basis["applicant"] = Request.digest(@item.values_at("applicant_id", "identity_id", "reason", "requested_at"))
        defaults = { "amount_cents" => basis.dig("cash", "suggested_cents"), "intent" => @item["intent"] }
        actions = { "amount_cents" => basis["amount"], "intent" => intent }
      else
        Plan.verify_source!(@order)
        Plan.new(@order, @account, @item).verify_history!
        basis = { "current" => @account.current, "revision" => @account.revision, "state" => @order.state }
        defaults = actions = {}
      end
      state = { "原单与申请" => Request.digest([ @order.data, @order.payment, @order.fee, @order.refund, @order.refunded ]),
        "会员与试算" => Request.digest(basis), "方案" => Request.digest(actions) }
      payload = [ @account.actor&.id, @order.id, @item["refund_no"], @decision, state ]
      Appointments::RefundReview::Quote.new(basis, { "actions" => defaults }, actions, verifier.generate(payload))
    end

    def decide!(ticket, changes, note)
      quote = preview(changes)
      verify_ticket!(quote, ticket)
      case @decision
      when "reapply"
        return Request.reapply!(@account, @order, @item, Appointments::Change.note(note))
      when "retry"
        Receipt.apply_level!(@order, @item, @account)
      else
        decide_review!(quote, changes, note)
      end
      Request.save!(@order, @item, @decision, @account.actor)
      @item
    end

    private

    def verifier = Rails.application.message_verifier("membership-fee-review")

    def decide_review!(quote, changes, note)
      reject = @decision == "reject"
      raise Catalog::Error, quote.basis["blocked"] if quote.basis["blocked"]
      adjusted = quote.actions != quote.suggestion.fetch("actions")
      reason = reject || adjusted || note.present? ? Appointments::Change.note(note) : "按原申请和可退额度核准"
      @item.merge!("reviewer_id" => @account.actor.id, "reviewed_at" => Time.current.iso8601(6),
        "review_note" => Request.seal(@order, @item, reason, "review_note"), "review" => quote.basis, "changes" => changes)
      if reject
        @item["status"] = "rejected"
      else
        @item["approval"] = { "actions" => quote.actions, "approved_at" => @item["reviewed_at"], "method" => "manual" }
        @item["status"] = "approved"
      end
      @account.record_fee!("review", @item)
      if @item["kind"] == "fee_exit"
        unless reject
          @item["status"] = "succeeded"
          Receipt.apply_level!(@order, @item, @account)
        end
      else
        child = @order.refunds.lock.find_by!(number: @item.fetch("refund_no"), state: "pending", user: @order.user)
        @item["amount_cents"] = quote.actions.fetch("amount_cents") unless reject
        child.update!(state: @item["status"], cents: @item["amount_cents"], data: child.data.merge(
          "intent" => quote.actions["intent"] || @item["intent"], "decision" => { "choice" => reject ? "reject" : "approve" }))
        if reject && @order.pending_refunds.empty?
          @order.refund_status = @order.refunded.positive? ? "partial" : "none"
        end
      end
    end
  end
end
