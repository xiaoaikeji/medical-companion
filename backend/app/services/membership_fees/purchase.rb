module MembershipFees
  class Purchase
    def self.quote(session, code)
      Account.owner(session) do |account, identity|
        account.promote!("fee:#{account.user.id}:#{account.revision}")
        account.ensure_available!
        account.check_credit!
        offer = account.quote(code)
        proof = [ offer, account.current, SecureRandom.uuid ]
        offer.merge("ticket" => verifier.generate(proof, purpose: identity.id))
      end
    end

    def self.confirm!(session, ticket:)
      Account.owner(session) do |account, identity|
        data = verifier.verified(ticket, purpose: identity.id) if ticket.is_a?(String)
        raise Patients::Denied unless data
        offer, previous, key = data
        existing = account.records.fees.find_by("fee->>'confirmation' = ?", key)
        next existing if existing
        account.promote!("fee:#{account.user.id}:#{account.revision}")
        account.ensure_available!
        account.check_credit!
        raise Memberships::Conflict, "资格已变化，请重新报价" unless previous == account.current
        now = Time.current
        number = business_number!(now)
        account.confirm!(number: number, app: identity.app, offer: offer)
        row = account.records.find_by!(number: number)
        fee = { "confirmation" => key, "identity_id" => identity.id, "confirmed_at" => now.iso8601(6) }
        if row.cents.zero?
          fee["applied_at"] = now.iso8601(6)
          row.paid = 0
        else
          row.expires_at = now + Directory.payment_minutes.minutes
        end
        row.update!(app: identity.app, fee: fee, created_at: now)
        row
      end
    end

    def self.business_number!(now)
      5.times do
        number = BusinessNumber.generate(now)
        lock = MembershipRecord.sanitize_sql_array([ "SELECT pg_try_advisory_xact_lock(hashtextextended(?, 0))", "membership:#{number}" ])
        next unless MembershipRecord.connection.select_value(lock)
        return number unless MembershipRecord.exists?(number: number) || MembershipEvent.exists?(number: number)
      end
      raise Memberships::Conflict, "业务编号冲突，请重试"
    end

    def self.verifier = Rails.application.message_verifier("membership-fee-quote")
    private_class_method :verifier
  end
end
