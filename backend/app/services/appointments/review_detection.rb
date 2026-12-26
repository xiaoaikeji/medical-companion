module Appointments
  # No HTTP endpoint or default verdict. The platform adapter must verify
  # authenticity and correlate its own receipt with the exact submitted job.
  class ReviewDetection < Reviews
    def self.dispatch(id)
      client = adapter
      return :pending unless client
      jobs = locked(id) do |row|
        item = row.current
        item["checks"].filter_map do |part, state|
          next unless state == "pending" && item["result"].zero?
          payload = part == "text" ? row.read(row.content, "text") : ReviewPhoto.read(row, item, part.delete_prefix("photo:").to_i)
          context = [ row.order.app_id, row.id, row.version, part, item["key"] ]
          ticket = ReviewPhoto.cipher.encrypt_and_sign(context, purpose: "review detection")
          { app_id: row.order.app_id, ticket: ticket, request_id: Checkout.fingerprint(context.to_json), payload: payload }
        end
      end
      jobs.each { |job| client.submit(**job) }
      jobs.size
    end

    def self.receive!(message)
      client = adapter
      return :pending unless client
      result = client.verify(message)
      raise Patients::Denied unless result.is_a?(Hash) && result[:reference].is_a?(String) && result[:reference].present? &&
        result[:ticket].is_a?(String)
      return :pending unless result[:outcome].in?(%w[pass reject])
      context = ReviewPhoto.cipher.decrypt_and_verify(result[:ticket], purpose: "review detection")
      raise Patients::Denied unless context && context.first == result[:app_id]
      app, id, version, part, key = context
      locked(id) do |row|
        raise Patients::Denied unless row.order.app_id == app && row.control["history"].any? { |v| v["version"] == version && v["key"] == key }
        new(row).result!(version, part, result[:outcome], result[:reference])
      end
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveRecord::RecordNotFound
      raise Patients::Denied
    end

    def self.locked(id)
      Order.transaction do
        order = Order.appointments.lock.find(Review.find(id).order_id)
        row = Review.lock.find_by!(order_id: order.id, id: id)
        row.association(:order).target = order
        yield row
      end
    end

    def self.adapter = nil
    private_class_method :adapter, :locked
  end
end
