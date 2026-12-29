module Appointments
  # The buyer edits this appointment only. Never write through to the patient,
  # the checkout snapshot, a supplement or a former worker's assignment.
  class ContactChange
    include ContactFields

    EVENT = "appointment.contact_changed"
    class Invalid < StandardError; end

    def initialize(session)
      raise Patients::Denied unless session.is_a?(MiniProgramRole::BuyerSession)
      @session = session
    end

    def read(id)
      with_owner(id) { |order| summary(order) }
    end

    def update!(id, version:, changes:)
      with_owner(id) do |order|
        raise Catalog::Error unless order.lock_version == version
        summary(order) # Reject an inconsistent stored record before merging.
        person, remark = values(order, changes)
        raise Catalog::Error if order.current_contact == person && order.current_remark == remark

        worker = self.class.recipient(order)
        context = { "version" => version + 1 }
        if worker
          context.merge!("attempt_no" => order.assignment.fetch("attempt_no"), "taker_id" => order.taker_id, "taker_user_id" => worker)
        end
        entry = context.merge("user_id" => order.user_id, "at" => Time.current.iso8601(6), "contact" => person, "remark" => remark)
        history = order.details.fetch("contact_history", []) + [ entry ]
        order.update!(details: order.details.merge("contact_history" => history))
        raise Catalog::Error unless order.reload.lock_version == version + 1 && order.latest_contact_change == entry

        event = Log.record!(category: "appointment", action: EVENT, target: order, actor: order.user, source: "user",
          details: context.except("taker_user_id"))
        raise Catalog::Error unless event&.persisted? && event.action == EVENT && event.target_type == "Order" &&
          event.target_id == order.id && event.actor_type == "User" && event.actor_id == order.user_id &&
          event.status == "success" && event.details == context.except("taker_user_id")
        InvitationNotice.enqueue(event) if worker
        summary(order)
      end
    end

    # Both the original transaction and the worker must see this accepted
    # round. Never address an invitation, an unbound person or a disabled user.
    def self.recipient(order)
      fact = PatientOrders.facts(order)
      return unless fact.eligible && fact.taker_user_id && BusinessNumber::FORMAT.match?(fact.attempt_no)
      return unless Taker.live.lock("FOR SHARE NOWAIT").exists?(id: fact.taker_id, user_id: fact.taker_user_id, status: [ 1, 4 ])
      fact.taker_user_id if User.lock("FOR SHARE NOWAIT").exists?(id: fact.taker_user_id, status: "active")
    end

    private

    def with_owner(id)
      @session.transaction do |buyer|
        scope = Order.appointments.where(id: id, user_id: buyer.id)
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) do |order|
          raise Patients::Denied if order.patient.deleted_at
          verify!(order)
          yield order
        end
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      raise Catalog::Error
    end

    def verify!(order)
      raise Catalog::Error unless Materials.open?(order) && !order.fulfillment["started_at"] &&
        order.fulfillment["state"].in?([ nil, "pending", "rejected", "confirmed" ]) && order.payment.is_a?(Hash)
      if order.payment_status == "covered"
        raise Catalog::Error unless order.payment.keys == [ "covered_at" ] && !order.paid_at &&
          Time.iso8601(order.payment.fetch("covered_at")).between?(Time.iso8601(order.checkout.fetch("confirmed_at")), Time.current)
      else
        raise Catalog::Error if order.payment["covered_at"] || order.payment["closing"] || order.checkout["choice"] == "card"
      end
      # This is the existing read-only reconciliation. Before start a card
      # must still have the original hold, without a second availability check.
      Settlement.new(order).verify_settled!(releasing: order.checkout["choice"] == "card")
    end

    def summary(order)
      raw, remark = order.current_contact, order.current_remark
      raise Catalog::Error unless raw.is_a?(Hash) && raw.keys.sort == %w[name phone] && raw == contact(raw.symbolize_keys) &&
        raw.fetch("name").present? && !raw.fetch("name").include?("\0") && remark.is_a?(String) && remark.size <= 300 &&
        !normalized(remark).match?(/\p{Nd}{5}/)
      { version: order.lock_version, name: raw.fetch("name"), phone_tail: raw.fetch("phone").delete("^0-9").last(4),
        remark: remark }
    rescue Intake::Invalid
      raise Catalog::Error
    end

    def values(order, changes)
      data = order.current_contact.merge(changes.fetch("contact", {}))
      remark = changes.fetch("remark", order.current_remark)
      raise Invalid unless [ *data.values, remark ].all? { |value| value.is_a?(String) && !value.include?("\0") }
      person = contact(data.symbolize_keys)
      raise Invalid if person.fetch("name").blank? || normalized(person.fetch("name")).match?(/\p{Nd}{17}[\p{Nd}x]/)
      remark = remark.strip
      raise Invalid if remark.size > 300 || normalized(remark).match?(/\p{Nd}{5}/)

      # Include normalized copies in the comparison so that extra punctuation,
      # spacing and full-width digits cannot move a document into the order.
      reject_document_copies!(order.patient, [ person, remark ]) do |number|
        key = normalized(number)
        key.present? && [ *person.values, remark ].any? { |value| normalized(value).include?(key) }
      end
      [ person, remark ]
    rescue Intake::Invalid
      raise Invalid
    end

    def normalized(text)
      text.unicode_normalize(:nfkc).downcase.gsub(/[^\p{Alnum}]/, "")
    end
  end
end
