# Internal publishing service only. The operator supplies approved plain text,
# never an attachment ID, URL, client-selected release number or sample terms.
class TakerAgreement
  class Unavailable < StandardError; end

  ACTION = "taker.agreement"
  MAX_BYTES = 1.megabyte
  Release = Data.define(:version, :body, :published_at, :sha256, :event_id) do
    def inspect = "#<TakerAgreement::Release>"
  end

  def self.current(admin)
    authorized(admin) { |actor, rows| summary(actor, rows) }
  end

  # Publish a new immutable release, or explicitly close/reopen the verified
  # current release without replacing it. No booking setting defaults to open.
  def self.save!(admin, revision:, enabled:, text: nil)
    raise Unavailable unless [ true, false ].include?(enabled)
    body = plain_text(text) unless text.nil?
    blob = nil
    authorized(admin) do |actor, rows|
      raise Directory::Change::Conflict unless revision == summary(actor, rows).fetch(:revision)
      booking, operations = rows
      previous = descriptor(operations)
      before = snapshot(booking, previous)
      if body
        raise Unavailable unless operations.settings.fetch("agreements", {}).is_a?(Hash)
        operations.save! unless operations.persisted?
        version = SecureRandom.uuid
        packed = cipher.encrypt_and_sign(body, purpose: purpose(operations, version))
        blob = ActiveStorage::Blob.create!(filename: "agreement.bin", byte_size: packed.bytesize,
          checksum: Digest::MD5.base64digest(packed), content_type: "application/octet-stream", metadata: { analyzed: true })
        blob.upload(StringIO.new(packed), identify: false)
        attachment = operations.taker_agreements_attachments.create!(blob: blob)
        previous = { "version" => version, "attachment_id" => attachment.id,
          "sha256" => Digest::SHA256.hexdigest(body), "published_at" => Time.current.utc.iso8601(6) }
        operations.update!(settings: operations.settings.deep_merge("agreements" => { "taker" => previous }))
      elsif enabled
        raise Unavailable unless verified(rows, require_open: false)
      end
      booking.update!(settings: booking.settings.merge("taker_apply" => enabled))
      Log.record!(actor: actor, category: "settings", action: ACTION, target: operations.persisted? ? operations : booking,
        details: { before: before, after: snapshot(booking, previous), effective_at: Time.current.utc.iso8601(6) })
      summary(actor, rows)
    end
  rescue StandardError
    # In a rolled-back publication the blob row may already be gone while
    # its newly uploaded object still exists in the original service.
    blob.delete if blob && !ActiveStorage::Blob.exists?(id: blob.id)
    raise
  end

  def self.entry
    rows = records("FOR SHARE NOWAIT")
    return [ "closed", nil ] unless rows.first.settings["taker_apply"] == true
    release = verified(rows)
    release ? [ "open", release ] : [ "agreement_unavailable", nil ]
  end

  # The caller supplies only the release event from the locked applicant's
  # recorded assent. A newer publication never changes an accepted document.
  def self.accepted(audit)
    operations = Setting.lock("FOR SHARE NOWAIT").find_by(key: "operations")
    id = audit["agreement_event"]
    return unless operations && id.is_a?(Integer) && id.positive?
    event = history(operations).find_by(id: id)
    data = event&.details&.fetch("after", nil)
    return unless data.is_a?(Hash) && data["enabled"] == true &&
      data["version"] == audit["agreement_version"] && data["sha256"] == audit["agreement_sha256"]
    read(operations, event, data)
  end

  class << self
    private

    def authorized(admin)
      raise Directory::Change::Denied unless admin.is_a?(Admin) && admin.persisted?
      Setting.uncached do
        Setting.transaction(requires_new: true) do
          actor = Admin.lock.find(admin.id)
          raise Directory::Change::Denied unless Setting.lock.find_by(key: "admin_user_access:#{actor.id}") &&
            [ actor.role, actor.session_version ] == [ admin.role, admin.session_version ] &&
            Directory::Change.manage?(Admins::UserAccess.new(actor), actor)
          yield actor, records(true)
        end
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      raise Directory::Change::Conflict
    end

    def records(lock)
      keys = %w[booking operations]
      rows = Setting.where(key: keys).order(:key).lock(lock).index_by(&:key)
      keys.map { |key| rows[key] || Setting.new(key: key) }
    end

    def descriptor(operations)
      data = operations.settings["agreements"]
      value = data["taker"] if data.is_a?(Hash)
      return {} unless value.is_a?(Hash) && value["version"].is_a?(String) &&
        value["version"].match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/) &&
        value["attachment_id"].is_a?(Integer) && value["attachment_id"].positive? &&
        value["sha256"].is_a?(String) && value["sha256"].match?(/\A[0-9a-f]{64}\z/) &&
        value["published_at"].is_a?(String) && value["published_at"].match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}Z\z/)
      value.slice("version", "attachment_id", "sha256", "published_at")
    end

    def snapshot(booking, release)
      release.merge("enabled" => booking.settings["taker_apply"] == true)
    end

    def summary(actor, rows)
      booking, operations = rows
      data = snapshot(booking, descriptor(operations))
      # Attaching an encrypted file can touch the parent after the save.
      # Only a committed release, a gate change or a grant change stales it.
      basis = [ actor.id, actor.session_version, actor.role, rows.map(&:id), data, history(operations).maximum(:id) ]
      { revision: Digest::SHA256.hexdigest(basis.to_json), enabled: data["enabled"], version: data["version"] }
    end

    def history(operations)
      Log.where(category: "settings", source: "admin", actor_type: "Admin", action: ACTION, status: "success",
        target_type: "Setting", target_id: operations.id)
    end

    def verified(rows, require_open: true)
      booking, operations = rows
      return unless operations.persisted?
      data = snapshot(booking, descriptor(operations))
      event = history(operations).order(id: :desc).first
      return unless event && event.details["after"] == data && (!require_open || data["enabled"])
      read(operations, event, data)
    end

    def read(operations, event, data)
      version, id = data.values_at("version", "attachment_id")
      return unless version.is_a?(String) && version.match?(/\A[0-9a-f-]{36}\z/) && id.is_a?(Integer) &&
        data["published_at"].is_a?(String) && Time.iso8601(data["published_at"]) <= Time.current
      attachment = operations.taker_agreements_attachments.lock("FOR SHARE NOWAIT").find_by(id: id)
      return unless attachment
      blob = attachment.blob
      return unless blob.content_type == "application/octet-stream" && blob.byte_size.between?(1, MAX_BYTES * 10)
      body = plain_text(cipher.decrypt_and_verify(blob.download, purpose: purpose(operations, version)))
      return unless Digest::SHA256.hexdigest(body) == data["sha256"]
      Release.new(version, body, data["published_at"], data["sha256"], event.id)
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveStorage::FileNotFoundError, ArgumentError, Unavailable
      nil
    end

    def plain_text(value)
      raise Unavailable unless value.is_a?(String) && value.bytesize.between?(1, MAX_BYTES)
      body = value.dup.force_encoding(Encoding::UTF_8)
      raise Unavailable unless body.valid_encoding? && body.present? && !body.match?(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/)
      body
    end

    def purpose(operations, version) = "taker-agreement/#{operations.id}/#{version}"

    def cipher
      key = Rails.application.key_generator.generate_key("taker agreement v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end
  end
end
