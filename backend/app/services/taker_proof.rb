class TakerProof < RestrictedImage
  MAX_FILES = 5
  PURPOSE = PURPOSES.fetch(:content_image).merge(label: "证明图片").freeze

  def initialize(file, taker_id, skill_id)
    super(file, label: PURPOSE[:label], scope: self.class.scope(taker_id, skill_id))
  end

  def self.scope(taker_id, skill_id) = "proof/#{taker_id}/#{skill_id}"

  def self.cipher
    key = Rails.application.key_generator.generate_key("personnel proof v1", 32)
    ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
  end

  def self.read(item, id)
    unpack(item.proofs_attachments.find(id), scope(item.taker_id, item.skill_id))
  end
end
