# Reuse image validation, orientation and metadata stripping. Only ciphertext
# reaches Active Storage. Even a bucket URL cannot serve a readable certificate.
class TakerProof < MediaUpload
  MAX_FILES = 5
  PURPOSE = PURPOSES.fetch(:content_image).merge(label: "证明图片").freeze

  def initialize(file, taker_id, skill_id)
    super(file, as: :content_image)
    @purpose = PURPOSE
    @scope = self.class.scope(taker_id, skill_id)
  end

  def self.scope(taker_id, skill_id) = "proof/#{taker_id}/#{skill_id}"

  def self.cipher
    key = Rails.application.key_generator.generate_key("personnel proof v1", 32)
    ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
  end

  def self.read(item, id)
    attachment = item.proofs_attachments.find(id)
    type, data = cipher.decrypt_and_verify(attachment.blob.download, purpose: scope(item.taker_id, item.skill_id))
    raise Invalid unless IMAGES.value?(type) && data.present?

    [ type, Base64.strict_decode64(data) ]
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveStorage::FileNotFoundError, ArgumentError, Invalid
    raise Invalid, "证明图片无法读取，请核对材料"
  end

  private

  def store_blob!(io)
    io.rewind
    packed = self.class.cipher.encrypt_and_sign([ content_type, Base64.strict_encode64(io.read) ], purpose: @scope)
    blob = ActiveStorage::Blob.create!(filename: "proof.bin", byte_size: packed.bytesize,
      checksum: Digest::MD5.base64digest(packed), content_type: "application/octet-stream", metadata: { analyzed: true })
    blob.upload(StringIO.new(packed), identify: false)
    blob
  rescue StandardError
    blob&.purge
    raise
  end
end
