module Memberships
  class Account
    include Purchases
    include Refunds

    BASIC = { "level" => "basic", "source" => "basic", "purchase" => nil }.freeze
    attr_reader :user, :rules, :actor

    def self.read(user)
      raise Denied unless Memberships.enabled?

      new(user, Rules.current).freeze
    end

    # The host supplies trusted settlement facts. Only the authenticated endpoints may
    # initiate a purchase, gift or a decision. Never accept an account ID from a callback.
    def self.write(user, actor: nil, action: nil)
      raise Denied unless Memberships.enabled? && user.persisted?

      ApplicationRecord.uncached do
        ApplicationRecord.transaction(requires_new: true) do
          admin = Memberships.authorize!(actor, action, user) if action
          unless Setting.exists?(key: "membership")
            Setting.insert_all([ { key: "membership" } ], unique_by: :key)
          end
          rules = Rules.current(lock: true)
          account = User.lock.find(user.id)
          raise Denied if account.status == "cancelled"
          if admin && !Memberships.allowed?(admin, Admins::UserAccess.new(admin), action, account)
            raise Denied
          end
          instance = new(account, rules, actor: admin, action: action)
          begin
            yield instance
          ensure
            instance.freeze
          end
        end
      end
    rescue ActiveRecord::RecordNotUnique
      raise Conflict, "业务编号已使用，请核对原记录"
    end

    def initialize(user, rules, actor: nil, action: nil)
      @policy = Memberships.policy
      @user, @rules, @actor, @action = user, rules, actor, action
    end

    private_class_method :new

    def events = MembershipEvent.where(user_id: user.id)
    def records = MembershipRecord.where(user_id: user.id)
    def latest = events.where.not(qualification: nil).order(id: :desc).first
    def current = latest&.qualification || BASIC
    def level = rules.level(current["level"])
    def revision = "#{rules.version}-#{latest&.id || 0}"

    def progress(pending: false, exclude: nil)
      Account.totals(records.where(state: "completed").includes(:refunds), pending: pending, exclude: exclude)
    end

    def self.totals(completed, pending: false, exclude: nil)
      totals = { "count" => 0, "amount" => 0 }
      completed.each do |row|
        offsets = row.refunds.reject { |r| r.id == exclude }.select { |r| r.state == "success" || (pending && r.state.in?(%w[pending approved])) }
        amount = row.cents - offsets.sum(&:cents)
        count, cents = Memberships.policy.contribution(row.kind, amount, offsets.any?)
        totals["count"] += count
        totals["amount"] += cents
      end
      totals
    end

    def status
      totals = progress
      following = rules.automatic.find { |item| item["rank"] > level["rank"] }
      { level: level.slice("code", "name", "description", "minimum", "discount", "services", "overrides"),
        source: current["source"], progress: totals, basis: rules.basis, next_level: following&.slice("code", "name", rules.basis),
        remaining: following && [ following[rules.basis] - totals[rules.basis], 0 ].max,
        offers: rules.levels.filter_map { |item| quote(item["code"]) if purchasable?(item) } }
    end

    def benefit(service:, subtotal:)
      Memberships.number!(service)
      amount!(subtotal)
      { "level" => level["code"], "acquisition" => latest&.id, "version" => rules.version,
        "discount" => rules.benefit(level["code"], service, subtotal) }
    end

    def complete!(number:, kind:, cents:, app: nil, snapshot: nil)
      amount!(cents)
      Memberships.number!(number)
      raise Error, "请核对进度来源" unless kind.in?(%w[service card redemption])
      raise Error, "核销不能重复计算购卡金额" if kind == "redemption" && !cents.zero?
      if app && !UserApp.for_app(app).exists?(user_id: user.id)
        raise Denied
      end
      if snapshot
        origin = events.where.not(qualification: nil).find_by(id: snapshot["acquisition"])
        assigned = origin&.qualification || BASIC
        raise Error, "优惠归属不符" unless kind == "service" && assigned["level"] == snapshot["level"]
        raise Error, "请核对原订单优惠" if !origin && (snapshot["acquisition"] || snapshot["discount"] != 0)
        amount!(snapshot["discount"])
        snapshot = snapshot.slice("acquisition", "level", "discount", "version")
      end
      facts = { "cents" => cents, "kind" => kind, "appid" => app&.appid, "snapshot" => snapshot }
      once("complete", number, facts) do
        records.create!(number: number, kind: kind, state: "completed", cents: cents, data: facts.compact)
        promotion
      end
    end

    def promote!(key)
      ensure_writer!
      result = promotion
      record_event!("publish", key, {}, result) if result
    end

    def gift!(code:, reason:, expected:, key:)
      raise Denied unless @action == :gift && actor

      facts = { "level" => code, "reason" => Memberships.reason!(reason), "expected" => expected }
      once("gift", key, facts) do
        raise Conflict, "资格或设置已变化，请刷新核对" unless expected == revision

        target = rules.level(code)
        raise Error, "只能赠送更高的开放等级" unless target["enabled"] && target["rank"] > level["rank"]

        qualification(target, "gift")
      end
    end

    private

    def ensure_writer!
      raise Denied if frozen? || !Memberships.enabled? || Memberships.policy != @policy
    end

    def amount!(value)
      raise Error, "金额必须为非负整数分" unless value.is_a?(Integer) && value.between?(0, 9_999_999_999)
    end

    def qualification(item, source, purchase = nil)
      { "level" => item.fetch("code"), "source" => source, "purchase" => purchase }
    end

    def promotion(from = current)
      target = rules.eligible(progress)
      qualification(target, "auto") if target["rank"] > rules.level(from["level"])["rank"]
    end

    def once(action, number, facts)
      ensure_writer!
      key = "#{action}:#{Memberships.number!(number)}"
      if (prior = MembershipEvent.find_by(event_key: key))
        unless prior.user_id == user.id && prior.actor_id == actor&.id && prior.details["input"] == facts
          raise Conflict, "该编号与原业务不符"
        end
        return prior
      end
      before = current
      result = yield
      record_event!(action, key, { "input" => facts }, result, number, before)
    end

    def record_event!(action, key, details, result, number = nil, before = current)
      event = events.create!(action: action, event_key: key, actor: actor, number: number, qualification: result,
        details: details.merge("before" => before, "from" => rules.level(before["level"])["name"],
          "to" => rules.level((result || before)["level"])["name"]), version: rules.version)
      if actor || result
        Log.record!(actor: actor, source: actor ? "admin" : "system", category: "membership", action: "membership.#{action}", target: user,
          details: { version: rules.version, reason: details.dig("input", "reason"), number: number,
            previous: rules.level(before["level"])["name"], current: rules.level((result || before)["level"])["name"],
            source: (result || before)["source"], decision: details.dig("input", "choice") }.compact)
      end
      event
    end
  end
end
