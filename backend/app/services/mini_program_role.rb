# Keep one role per live login digest. Identity, account, app and expiry are
# authenticated by MiniProgramSession before this narrower authorization.
class MiniProgramRole
  class Changed < StandardError; end
  class Unavailable < StandardError; end
  class Ineligible < StandardError; end

  VERSION = /\A[0-9a-f]{64}\z/

  class BuyerSession < Patients::Session
    def initialize(app:, token:, role_version:)
      super(app: app, token: token)
      @role_version = role_version
    end

    def transaction(**options)
      super do |user, identity|
        MiniProgramRole.check_buyer!(identity, @token, @role_version)
        yield user, identity
      end
    end
  end

  # Only the original service, inside this block, can combine the proof
  # with the person it locks for this particular round of the order.
  class StaffSession < Patients::Session
    def initialize(app:, token:, role_version:)
      super(app: app, token: token)
      @role_version = role_version
    end

    def transaction(**options)
      super do |user, identity|
        role = MiniProgramRole.new(identity, @token)
        role.verify!("staff", @role_version)
        proof = WorkerProof.new(user.id, role)
        begin
          yield user, proof
        ensure
          proof.close
        end
      end
    end
  end

  class WorkerProof
    attr_reader :user_id

    def initialize(user_id, role)
      @user_id, @role = user_id, role
    end

    def matches?(person) = @role&.current_person?(person) == true
    def close = @role = nil
    def inspect = "#<WorkerProof>"
  end
  private_constant :WorkerProof

  def self.current_worker?(proof, person)
    proof.instance_of?(WorkerProof) && proof.matches?(person)
  end

  def self.check_buyer!(identity, token, version)
    # Unchanged clients remain valid only on a never-switched login.
    if version.nil?
      return unless identity.role_sessions.key?(MiniProgramSession.session_digest(token, identity.user))
      raise Changed
    end
    new(identity, token).verify!("user", version)
  end

  def initialize(identity, token, lock: false)
    @identity = identity
    @digest = MiniProgramSession.session_digest(token, identity.user)
    @app_epoch = identity.app.staff_epoch
    @entry = identity.role_sessions[@digest]
    raise Unavailable unless valid_entry?
    people = Taker.live.where(user_id: identity.user_id).select(:id, :user_id, :deleted_at, :status, :staff_epoch).limit(2)
    people = people.lock("FOR SHARE NOWAIT") if lock
    @person = people.to_a.first
    raise Unavailable if people.size > 1 || (@person && !Taker::STATUSES.key?(@person.status))
  end

  def inspect = "#<MiniProgramRole>"

  def state
    { role: current_role, role_version: version, can_enter: eligible?, status: @person&.status }
  end

  def switch!(target, expected)
    verify!(target == "staff" ? "user" : "staff", expected)
    raise Ineligible if target == "staff" && !eligible?

    @entry = { "revision" => SecureRandom.hex(32), "worker" => (scope(@person) if target == "staff") }
    @identity.update!(role_sessions: @identity.role_sessions.merge(@digest => @entry))
    raise Unavailable unless @identity.reload.role_sessions.fetch(@digest) == @entry
    state
  end

  def verify!(role, expected)
    raise Changed unless expected.is_a?(String) && VERSION.match?(expected) &&
      role == current_role && ActiveSupport::SecurityUtils.secure_compare(version, expected)
  end

  def current_person?(person)
    person.is_a?(Taker) && person.user_id == @identity.user_id && person.deleted_at.nil? &&
      person.status.in?([ 1, 4 ]) && @entry&.fetch("worker").eql?(scope(person))
  end

  private

  def valid_entry?
    return true unless @identity.role_sessions.key?(@digest)
    return false unless @entry.is_a?(Hash) && @entry.keys.sort == %w[revision worker] &&
      @entry["revision"].is_a?(String) && VERSION.match?(@entry["revision"])
    worker = @entry["worker"]
    worker.nil? || (worker.is_a?(Array) && worker.size == 3 && worker.all? { |n| n.is_a?(Integer) && !n.negative? })
  end

  def eligible? = @person.present? && @person.status.in?([ 1, 4 ])
  def scope(person) = [ @app_epoch, person&.id, person&.staff_epoch ]
  def current_role = current_person?(@person) ? "staff" : "user"

  def version
    Digest::SHA256.hexdigest([ "role-v1", @identity.appid, @identity.id, @digest, @entry&.fetch("revision"),
      scope(@person), current_role, eligible? ].to_json)
  end
end
