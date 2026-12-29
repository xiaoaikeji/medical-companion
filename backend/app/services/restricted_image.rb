# Active Storage holds ciphertext only. Each restricted use supplies its own
# key and binding. Never register it as a public MediaUpload purpose.
class RestrictedImage < MediaUpload
  def initialize(file, label:, scope:)
    super(file, as: :content_image)
    @purpose = @purpose.merge(label: label)
    @scope = scope
  end

  # Keep the cipher inside its restricted purpose. An uploader needs only
  # the ability to seal bytes, never access to the decryption object.
  def self.pack(type, bytes, purpose)
    cipher.encrypt_and_sign([ type, Base64.strict_encode64(bytes) ], purpose: purpose)
  end

  def self.unpack(attachment, purpose)
    type, data = cipher.decrypt_and_verify(attachment.blob.download, purpose: purpose)
    raise Invalid unless IMAGES.value?(type) && data.present?

    [ type, Base64.strict_decode64(data) ]
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveStorage::FileNotFoundError, ArgumentError, Invalid
    raise Invalid, "图片无法读取，请核对材料"
  end

  private

  def store_blob!(io)
    io.rewind
    packed = self.class.pack(content_type, io.read, @scope)
    blob = ActiveStorage::Blob.create!(filename: "proof.bin", byte_size: packed.bytesize,
      checksum: Digest::MD5.base64digest(packed), content_type: "application/octet-stream", metadata: { analyzed: true })
    blob.upload(StringIO.new(packed), identify: false)
    blob
  rescue StandardError
    blob&.purge
    raise
  end
end
