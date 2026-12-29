module Points
  # Only trusted business services call these methods. The admin endpoint can only call adjust!.
  class Ledger
    def initialize(user)
      @user_id = user.id
    end

    def grant!(key:, source:, number:, amount:, remark:, app: nil, order_id: nil, days: nil)
      write("grant", key, source: source, number: number, amount: amount, remark: remark,
        appid: app&.appid, order_id: order_id, days: days) do
        if app && (!app.persisted? || !UserApp.for_app(app).exists?(user_id: @user_id))
          raise Denied, "来源与账号不符"
        end
        credit(days)
      end
    end

    def hold!(key:, source:, number:, amount:, deadline:, app: nil, order_id: nil)
      write("hold", key, source: source, number: number, amount: amount, deadline: deadline,
        appid: app&.appid, order_id: order_id, remark: "待确认") do
        raise Denied if app && (!app.persisted? || !UserApp.for_app(app).exists?(user_id: @user_id))
        unless deadline.is_a?(Time) && deadline.after?(@book.now)
          unless deadline.nil? && source == "checkout" && order_id && Points.policy.respond_to?(:covered_hold?) &&
              Points.policy.covered_hold?(@user, order_id, number, amount)
            raise Error, "冻结期限无效"
          end
        end

        record(allocation: @book.allocate(amount))
      end
    end

    def settle!(key:, hold:, outcome:, paid_at: nil)
      raise Error, "冻结记录无效" unless hold.is_a?(PointOperation) && hold.kind == "hold"
      raise Pending, "支付结果待核实，#{Points.label}继续冻结" unless outcome.in?(%i[paid closed])
      kind = outcome == :paid ? "spend" : "release"
      related(kind, key, hold, hold.number, hold.amount, outcome == :paid ? "确认抵扣" : "确认未付关单",
        paid_at: paid_at) do |original|
        if original.order_id && original.source == "checkout" && Points.policy == PeizhenPoints
          order = Appointments::Reservation.verify!(original.number, @user.id, outcome)
          raise Pending if order&.payment_no && outcome == :paid && paid_at != order.paid_at
        end
        raise Conflict, "该笔冻结#{Points.label}已处理" unless @book.holds.key?(original.id)
        if outcome == :paid
          earliest = order&.payment_no ? original.created_at.floor : original.created_at
          unless paid_at.is_a?(Time) && paid_at.between?(earliest, [ original.deadline, @book.now ].compact.min)
            raise Pending, "请核对实际付款时间"
          end
        elsif paid_at
          raise Error, "关单与付款信息冲突"
        end
        record(allocation: original.allocation)
        if outcome == :paid
          # JSONB object order is not the order in which the lots were held.
          @book.ordered.each do |batch|
            take = original.allocation[batch.entry.id.to_s]
            append(-take, batch.entry.id) if take
          end
        end
        if outcome == :closed
          reload_book
          clear_due!
        end
      end
    end

    def return!(key:, spend:, number:, amount:, responsibility:, remark:)
      related("return", key, spend, number, amount, remark, responsibility: responsibility) do |original|
        raise Error, "须关联原抵扣" unless original.kind == "spend"

        credits, skipped, extensions = @book.return_plan(original, amount, responsibility)
        record(discarded: skipped, extensions: extensions)
        credits.each { |id, (n, expiry)| append(n, id, expiry) }
      end
    end

    def revoke!(key:, grant:, number:, amount:, remark:)
      related("revoke", key, grant, number, amount, remark) do |original|
        raise Error, "须关联原赠分" unless original.kind == "grant"

        entry = original.entries.sole
        raise Conflict, "超过可追回数量，请重新核实" if amount > @book.recoverable(original)
        yield @book, original if block_given?

        record(allocation: @book.allocate(amount, first: entry.id, recovery: true))
        append(-amount, entry.id)
      end
    end

    def adjust!(key:, actor:, direction:, amount:, remark:, revision:, correction_id: nil)
      raise Denied unless actor&.persisted? && direction.in?(%w[manual_add manual_sub])

      write(direction, key, actor: actor, source: "admin", number: key, amount: amount, remark: remark,
        reference_id: correction_id, revision: revision) do
        first = correction_source(direction, correction_id, amount)
        if direction == "manual_add"
          credit(nil)
        else
          parts = @book.allocate(amount, first: first)
          record
          debit(parts)
        end
        Log.record!(category: "points", action: "points.adjust", actor: @actor, target: @user,
          details: { operation_id: @operation.id, delta: @balance - @book.balance, balance: @balance,
                     entry_ids: @operation.entries.pluck(:id), correction_id: correction_id }.compact)
      end
    end

    # Only the locked, terminal transaction can have a new receipt while
    # the account is still active. Debit each original batch without editing it.
    def waive_on_closure!(receipt)
      raise Denied unless receipt.is_a?(AccountClosure) && receipt.persisted? &&
        receipt.user_id == @user_id && User.connection.transaction_open?

      receipt.reload
      write("waive", "closure:#{receipt.number}", source: "account_closure", number: receipt.number,
        amount: receipt.points, remark: "本人确认注销并放弃全部可用积分") do
        raise Denied unless @user.status == "active" && @book.held.zero? && @book.available == receipt.points
        parts = @book.allocate(receipt.points)
        record
        debit(parts)
      end
    end

    def expire!
      locked { clear_due! }
    end

    private

    def related(kind, key, ref, number, amount, remark, **extra)
      raise Error, "原记录无效" unless ref.is_a?(PointOperation) && ref.persisted?

      write(kind, key, source: ref.source, number: number, amount: amount, remark: remark,
        reference_id: ref.id, appid: ref.appid, order_id: ref.order_id, **extra) do
        original = @book.operations.fetch(ref.id) { raise Denied, "原记录与账号不符" }
        raise Denied unless original.attributes == ref.attributes
        yield original
      end
    end

    def correction_source(direction, id, amount)
      return unless id

      correction = Correction.new(@book, id)
      correction.verify!(direction: direction, amount: amount)
      correction.original.entries.sole.id if direction == "manual_sub"
    end

    def locked(actor = nil, action = :adjust)
      raise Denied unless Points.enabled?

      ApplicationRecord.uncached do
        ApplicationRecord.transaction(requires_new: true) do
          @operation = @settings = nil
          @actor = actor && Points.authorize!(actor, action, User.find(@user_id))
          @user = User.lock.find(@user_id)
          raise Denied if @user.status == "cancelled"
          if actor && !Points.allowed?(@actor, Admins::UserAccess.new(@actor), action, @user)
            raise Denied
          end
          @now = Time.current.floor(6)
          @balance = @user.points
          reload_book
          result = yield
          reload_book
          result
        end
      end
    rescue ActiveRecord::RecordNotUnique
      raise Conflict, "操作编号或业务事件已使用，请核对原记录"
    end

    def write(kind, key, actor: nil, revision: nil, **data)
      amount = data[:amount]
      unless amount.is_a?(Integer) && amount.between?(1, MAX) &&
          [ key, data[:number], data[:source] ].all? { |s| s.is_a?(String) && s.present? && s.size <= 100 } &&
          data[:remark].is_a?(String) && data[:remark].present? && data[:remark].size <= 300
        raise Error, "请核实操作编号、来源、正整数数量和原因"
      end
      raise Error, "该操作标识由到期任务保留" if key.start_with?("expiry:") || data[:source] == "expiry"
      raise Error, "请核实业务来源" if !actor && data[:source] == "admin"

      fingerprint = Digest::SHA256.hexdigest([ @user_id, kind, actor&.id, data.transform_values { |v|
        v.respond_to?(:iso8601) ? v.iso8601(6) : v
      } ].to_json)
      locked(actor, data[:reference_id] ? :correct : :adjust) do
        if (prior = PointOperation.find_by(operation_key: key))
          raise Conflict, "操作编号与原请求不符" unless prior.fingerprint == fingerprint
          next prior
        end
        if actor
          @settings = Settings.current(lock: true)
          raise Conflict, "信息已变化，请刷新后重新核对" unless revision == @book.revision(@settings)
        end
        clear_due!
        @attrs = data.except(:days, :responsibility).merge(kind: kind, operation_key: key, fingerprint: fingerprint)
        yield
        @operation
      end
    end

    def reload_book
      @book = Book.new(@user.reload, now: @now)
    end

    def credit(days)
      days = (@settings || Settings.current(lock: true)).valid_days if days.nil?
      raise Error, "有效期无效" unless days.is_a?(Integer) && days.between?(0, 99_999)

      record
      append(@operation.amount, nil, (@operation.created_at + days.days unless days.zero?))
    end

    def record(**metadata)
      @operation = PointOperation.create!(@attrs.merge(metadata, user: @user, actor: @actor, platform: @user.platform))
    end

    def debit(parts)
      parts.each { |id, n| append(-n, id.to_i) }
    end

    def clear_due!
      due = @book.due
      previous = @operation
      due.each do |batch|
        id = batch.entry.id
        key = "expiry:#{id}:#{batch.remaining}"
        @operation = PointOperation.create!(user: @user, platform: @user.platform, kind: "expire",
          source: "expiry", number: key, operation_key: key, fingerprint: Digest::SHA256.hexdigest(key),
          remark: "批次到期", amount: batch.free, reference_id: previous&.kind == "release" ? previous.id : nil)
        append(-batch.free, id)
      end
      @operation = previous
      reload_book if due.any?
    end

    def append(delta, source_id = nil, expiry = nil)
      before = @balance
      @balance += delta
      raise Error, "超出#{Points.label}记账范围" unless @balance.between?(-MAX, MAX)

      PointEntry.create!(point_operation: @operation, user: @user, order_id: @operation.order_id, source_id: source_id,
        kind: @operation.kind, points: delta, balance: @balance, remark: @operation.remark, expires_at: expiry,
        idempotency_key: "#{@operation.id}:#{source_id || 0}")
      # Conditional SQL update and replay share the same transaction and user lock.
      changed = User.where(id: @user_id, points: before).update_all(points: @balance)
      raise Mismatch, "账号 ##{@user_id} 汇总发生冲突" unless changed == 1
    end
  end
end
