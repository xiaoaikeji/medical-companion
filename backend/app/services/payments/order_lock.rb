class Payments::OrderLock
  def self.try_synchronize(operation, payment_no)
    # PostgreSQL session locks are reentrant on the same connection.
    name = "peizhen.#{operation}:#{payment_no}"
    held = ActiveSupport::IsolatedExecutionState[:starter_payment_locks] ||= Set.new
    return false unless held.add?(name)

    begin
      # The session lock spans the channel call without keeping a row lock or transaction open.
      ApplicationRecord.connection_pool.with_connection do |db|
        key = Digest::SHA256.digest(name).unpack1("q>")
        return false unless db.get_advisory_lock(key)

        begin
          yield
        ensure
          db.release_advisory_lock(key)
        end
      end
    ensure
      held.delete(name)
    end
  end
end
