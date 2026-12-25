module MembershipFees
  # Shares the existing ledger, qualification events and account lock. Only
  # verified purchases carry an app reference and a payment context.
  class Account < Memberships::Account
    def self.owner(session)
      raise Patients::Denied unless session.is_a?(Patients::Session) && Memberships.policy == PeizhenMemberships
      session.transaction do |user, identity|
        write(user) do |account|
          PeizhenCheckout.verify!(account.user, identity.app)
          yield account, identity
        end
      end
    end

    def self.locked(scope, actor: nil)
      raise Memberships::Denied unless Memberships.policy == PeizhenMemberships
      user = User.find(scope.pick(:user_id))
      write(user, actor: actor, action: (:review if actor)) do |account|
        order = scope.lock.find_by!(user_id: account.user.id)
        if actor && !Admins::UserAccess.new(account.actor).apps.exists?(order.app_id)
          raise Memberships::Denied
        end
        yield order, account
      end
    end

    def purchase!(id)
      records.fees.lock.find_by(id: Directory.id(id)) || raise(Patients::Denied)
    end

    def ensure_available!
      if records.fees.any? { |row| row.pending_refunds.any? || row.refund_items.any? { |r| r["issue"] || r["follow_up"].present? } }
        raise Memberships::Conflict, "请先核实在途会费售后"
      end
    end

    def check_credit!
      return unless current["source"] == "paid"
      original = records.fees.find_by(number: current["purchase"])
      unless original&.active_purchase? && original.net == original.cents - original.refunded && original.data["target"] == current["level"]
        raise Memberships::Conflict, "请核实上一笔会费与升级抵扣"
      end
      Plan.verify_source!(original)
    end

    # A ledger method alone cannot declare a linked payment paid or closed.
    def settle!(number:, outcome:, cents:, receiver: nil)
      row = records.fees.find_by!(number: number)
      local_close = outcome == "closed" && !row.payment["prepay_attempted"]
      unless local_close || (receiver.is_a?(Payment) && receiver.settling?(row, outcome, cents))
        raise Memberships::Denied
      end
      super(number: number, outcome: outcome, cents: cents)
    end

    def valid_offer?(order)
      check_credit!
      identity = UserApp.for_app(order.app).lock("FOR SHARE").find_by(id: order.fee["identity_id"], user: user, status: "active")
      return false unless user.status == "active" && order.app.accessible? && order.data["appid"] == order.app.appid && identity
      return false if order.payment_no && order.payment.values_at("identity_id", "payer_id", "app_id", "appid") !=
        [ identity.id, identity.openid, order.app_id, order.app.appid ]
      original = events.find_by(number: order.number, action: "confirm")
      order.data["previous"] == current && original&.details&.dig("before") == current &&
        original.details.dig("input", "offer") == order.data.except("previous", "appid", "covered") &&
        order.cents == order.data["due"] && super
    rescue Catalog::Error, Memberships::Conflict
      false
    end

    def record_fee!(action, item, result = nil)
      ensure_writer!
      number = item.fetch("refund_no")
      input = { "choice" => item["status"] == "rejected" ? "reject" : "approve" } if action == "review"
      record_event!(action, "#{action}:#{number}", { "input" => input || {} }, result, number)
    end

    def restore!(order, item)
      intent = item.dig("approval", "actions", "intent")
      return unless intent.in?(%w[end manual]) && order.state != "ended"

      if current["purchase"] == order.number
        previous = order.data.fetch("previous")
        if previous["purchase"]
          original = records.fees.find_by(number: previous["purchase"])
          unless original&.active_purchase? && original.data["target"] == previous["level"]
            raise Memberships::Conflict, "原资格已失效，请核实关联单"
          end
          Plan.verify_source!(original)
        end
        result = intent == "manual" ? qualification(level, "manual") : promotion(previous) || previous
      end
      order.state = "ended"
      order.fee["voided_at"] = Time.current.iso8601(6)
      result
    end
  end
end
