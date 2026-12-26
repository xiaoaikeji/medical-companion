module Withdrawals
  class TransferProof < RestrictedImage
    attr_reader :digest

    def initialize(file, row, reference)
      super(file, label: "转账凭证", scope: self.class.scope(row, reference))
    end

    def self.scope(row, reference)
      [ "withdrawal", row.id, row.withdrawal_no, row.user_id, row.handler_id, row.net, reference ].to_json
    end

    def self.cipher
      key = Rails.application.key_generator.generate_key("withdrawal transfer proof v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end

    def self.read(row, id)
      raise Patients::Denied unless row.paid? && id && row.details["proof_id"] == id
      type, bytes = unpack(row.transfer_proofs_attachments.find(id), scope(row, row.transfer_no))
      raise Patients::Denied unless Digest::SHA256.hexdigest(bytes) == row.proof_digest
      [ type, bytes ]
    end

    private

    def store_blob!(io)
      io.rewind
      @digest = Digest::SHA256.hexdigest(io.read)
      super
    end
  end
end
