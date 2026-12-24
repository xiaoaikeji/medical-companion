module Points
  # Replay under the account lock. A batch is a positive entry, never an independent balance.
  class Book
    Batch = Struct.new(:entry, :root_id, :remaining, :held) do
      def expired?(at) = entry.expires_at && entry.expires_at <= at
      def free = remaining - held
    end

    attr_reader :balance, :batches, :holds, :operations, :corrections, :returned, :recovered, :extensions, :now

    def self.read(user)
      raise Denied unless Points.enabled?

      User.transaction { new(User.lock("FOR SHARE").find(user.id)) }
    end

    def initialize(user, now: Time.current.floor(6))
      @user = user
      @now = now
      @balance = 0
      @batches, @holds, @operations, @extensions = {}, {}, {}, {}
      @corrections = {}
      @returned, @recovered = Hash.new(0), Hash.new(0)
      PointOperation.where(user_id: user.id).order(:id).preload(:entries).each { |op| replay(op) }
      check(balance == user.points && batches.values.sum(&:remaining) == [ balance, 0 ].max)
    end

    def ordered
      batches.values.sort_by { |b| [ b.entry.expires_at ? 0 : 1, b.entry.expires_at, b.entry.id ] }
    end

    def held = holds.values.sum(&:amount)
    def due = batches.values.select { |b| b.free.positive? && b.expired?(now) }
    def self.available(balance, held, due) = [ balance - held - due, 0 ].max
    def available = Book.available(balance, held, due.sum(&:free))
    def net = balance - due.sum(&:free)

    # Expired free units are already unavailable, including before the cleanup job.
    def recoverable(grant)
      original = operations[grant.id]
      raise Denied unless original&.kind == "grant" && original.attributes == grant.attributes

      entry = original.entries.sole
      batch = batches.fetch(entry.id)
      entry.points - recovered[entry.id] - (batch.expired?(now) ? batch.free : 0)
    end

    def revision(settings)
      Digest::SHA256.hexdigest([ @user.id, @user.updated_at, @user.status, operations.keys.last,
        balance, available, settings.revision, settings.valid_days ].to_json)
    end

    # Shared by the read-only estimate and the actual ledger operation.
    def return_plan(original, amount, responsibility)
      remaining = amount
      credits, skipped, extensions = {}, {}, {}
      original.entries.each do |entry|
        break if remaining.zero?
        take = [ remaining, -entry.points - returned[entry.id] ].min
        next if take.zero?

        batch = batches.fetch(entry.source_id)
        expiry = batch.entry.expires_at
        if batch.expired?(now)
          root = batch.root_id.to_s
          expiry, remember = Points.policy.return_expiry(now, responsibility, self.extensions[root])
          extensions[root] = expiry.iso8601(6) if remember
        end
        if expiry && expiry <= now
          skipped[entry.id] = take
        else
          credits[entry.id] = [ take, expiry ]
        end
        remaining -= take
      end
      raise Error, "超过原抵扣可返份额" unless remaining.zero?

      [ credits, skipped, extensions ]
    end

    def allocate(amount, first: nil, recovery: false)
      preferred = batches.fetch(first) if first
      choices = ordered
      choices.unshift(choices.delete(preferred)) if preferred
      result = {}
      choices.each do |batch|
        break if amount.zero?
        # An expired lot can still back an unresolved order. Resolve it before offsetting other lots.
        if recovery && batch.held.positive? && batch.free < amount
          raise Pending, "请先核实冻结#{Points.label}的订单是否已付款，确认抵扣或关闭订单后再追回"
        end
        next if batch.expired?(now) || !batch.free.positive?

        take = [ batch.free, amount ].min
        result[batch.entry.id] = take
        amount -= take
      end
      if amount.positive?
        raise Pending, "仍有#{Points.label}被冻结，请核实订单支付结果后再追回" if recovery && held.positive?
        raise Error, "可用数量不足" unless recovery && Points.policy.allow_debt?
      end
      result
    end

    private

    def replay(op)
      @current = op
      entries = op.entries.to_a
      check([ op.allocation, op.discarded, op.extensions ].all? { |data| data.is_a?(Hash) })
      check(op.discarded.empty? && op.extensions.empty? || op.kind == "return")
      check(op.discarded.values.all? { |n| n.is_a?(Integer) && n.positive? })
      check(op.platform == @user.platform)
      allocations = op.allocation.transform_keys(&:to_i)
      check(allocations.values.all? { |n| n.is_a?(Integer) && n.positive? })
      case op.kind
      when "hold"
        check(entries.empty? && allocations.values.sum == op.amount)
        holds[op.id] = op
        allocations.each { |id, n| batch(id).held += n }
      when "release", "spend"
        lock = holds.delete(op.reference_id)
        check(lock && op.amount == lock.amount && lock.allocation == op.allocation)
        allocations.each { |id, n| batch(id).held -= n }
        check(entries.empty?) if op.kind == "release"
        check(entries.to_h { |entry| [ entry.source_id, -entry.points ] } == allocations) if op.kind == "spend"
      when "revoke"
        check(entries.size == 1 && allocations.values.sum == [ op.amount, [ balance, 0 ].max ].min)
        check(operations[op.reference_id]&.kind == "grant")
        check(batch(entries.first.source_id).entry.point_operation_id == op.reference_id)
        recovered[entries.first.source_id] += op.amount
        allocations.each { |id, n| batch(id).remaining -= n }
      when "return"
        spend = operations[op.reference_id]
        check(spend&.kind == "spend")
        op.discarded.each { |id, n| returned[id.to_i] += n }
        entries.each { |entry| returned[entry.source_id] += entry.points }
        check((op.discarded.keys.map(&:to_i) + entries.map(&:source_id) - spend.entries.map(&:id)).empty?)
        spend.entries.each { |entry| check(returned[entry.id] <= -entry.points) }
        extensions.merge!(op.extensions)
      end
      unless op.kind.in?(%w[hold release])
        check(entries.sum { |e| e.points.abs } + op.discarded.values.sum == op.amount)
      end
      entries.each { |entry| apply(entry) }
      (allocations.keys + entries.map(&:source_id).compact).uniq.each do |id|
        next if op.kind == "return"
        b = batch(id)
        check(b.held >= 0 && b.free >= 0 && recovered[id] <= b.entry.points)
      end
      corrections[op.reference_id] = op if op.reference_id && Correction::REVERSE.key?(op.kind)
      operations[op.id] = op
    end

    def apply(entry)
      @balance += entry.points
      check(entry.kind == @current.kind && entry.balance == balance)
      if entry.points.positive?
        root = entry.id
        if entry.kind == "return"
          spend = operations.fetch(@current.reference_id).entries.find { |e| e.id == entry.source_id }
          root = batch(spend.source_id).root_id
        end
        batches[entry.id] = Batch.new(entry, root, entry.points.clamp(0, [ balance, 0 ].max), 0)
      elsif entry.kind != "revoke"
        batch(entry.source_id).remaining += entry.points
        recovered[entry.source_id] -= entry.points if entry.kind == "expire"
      end
    end

    def batch(id) = batches.fetch(id) { check(false) }

    def check(value)
      return if value

      raise Mismatch, "账号 ##{@user.id} 账实不符，请核对操作 ##{@current&.id || 0}、批次和余额"
    end
  end
end
