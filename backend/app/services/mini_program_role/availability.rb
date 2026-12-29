class MiniProgramRole
  # A preference only. Dispatch still verifies qualification, schedule, leave
  # and conflicts. Previously accepted orders and outstanding invites stay put.
  class Availability
    ACTION = "taker.availability"

    def initialize(session, role_version:)
      raise Patients::Denied unless session.is_a?(StaffSession)
      @session, @role_version = session, role_version
    end

    def read
      with_person { |person, _| snapshot(person) }
    end

    def update!(status:, version:)
      with_person do |person, user|
        before = snapshot(person)
        unless status.is_a?(Integer) && status.in?([ 1, 4 ]) && status != before[:status] &&
            version.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(before[:version], version)
          raise Catalog::Error, "请重新核对接单状态"
        end
        person.update!(status: status)
        Log.record!(source: "user", category: "personnel", action: ACTION, target: person, actor: user,
          details: { before_status: before[:status], after_status: status })
        after = snapshot(person.reload)
        raise Catalog::Error, "接单状态待核实" unless after[:status] == status && after[:version] != before[:version]
        after
      end
    end

    private

    def with_person
      @session.transaction do |user, proof|
        person = Taker.live.lock.find_by!(user: user, status: [ 1, 4 ])
        raise Patients::Denied unless MiniProgramRole.current_worker?(proof, person)
        yield person, user
      end
    end

    # Two switches can share a timestamp. Include the last committed change
    # so an old page cannot overwrite a new preference even after a round trip.
    def snapshot(person)
      last = Log.where(source: "user", category: "personnel", action: ACTION,
        target_type: "Taker", target_id: person.id).maximum(:id)
      values = [ @role_version, person.id, person.user_id, person.staff_epoch, person.updated_at.iso8601(6), person.status, last ]
      { status: person.status, version: Digest::SHA256.hexdigest(values.to_json) }
    end
  end
end
