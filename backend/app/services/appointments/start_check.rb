module Appointments
  # Authorization and material checks apply equally to verification and
  # assistance. Never use a caller-supplied calendar or a cached ready label.
  class StartCheck
    class PassReview < Catalog::Error; end

    def initialize(order, person)
      @order, @person = order, person
    end

    def call
      entry = nil
      now, finish = ServiceWindow.new(@order, @person).check! do
        time, entry = settlement!
        time
      end
      [ now, finish, entry ]
    end

    private

    def settlement!
      Settlement.new(@order).verify_settled!
      now = Time.current.floor(6)
      [ now, Redemption.start_entry!(@order, now) ]
    rescue Catalog::Error => error
      raise unless @order.checkout["choice"] == "card"
      raise PassReview, error.message
    end
  end
end
