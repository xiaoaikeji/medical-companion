# An isolated stand-in for the missing server-side identity switch.
module AppointmentWorker
  def as_worker(account = @worker)
    access = Appointments::InvitationAccess.singleton_class
    original = access.instance_method(:current_worker?)
    access.define_method(:current_worker?) { |identity, person| identity.user_id == account.id && person.user_id == account.id }
    access.send(:private, :current_worker?)
    yield
  ensure
    access.define_method(:current_worker?, original)
    access.send(:private, :current_worker?)
  end
end
