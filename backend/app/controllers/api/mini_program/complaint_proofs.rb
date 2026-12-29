module Api
  module MiniProgram
    # Raw bytes never go into the order, a public URL or the activity log.
    # The official ComplaintPhoto uploader encrypts the stripped image.
    class ComplaintProofs
      LIMIT = MediaUpload::PURPOSES.fetch(:content_image).fetch(:limit)
      Mismatch = AppointmentSubmission::InvalidAppointmentResult
      attr_reader :files

      def self.attachments(order, item)
        ids = item["attachment_ids"]
        raise Mismatch unless ids.is_a?(Array) && ids.uniq == ids && ids.all? { |id| id.is_a?(Integer) && id.positive? }
        rows = order.complaint_photos_attachments.where(id: ids).includes(:blob).index_by(&:id)
        ids.map { |id| rows.fetch(id) }
      end

      def self.image(data)
        type, bytes = data
        raise Mismatch unless MediaUpload::IMAGES.value?(type) && bytes.is_a?(String) && bytes.bytesize.between?(1, LIMIT) &&
          Marcel::MimeType.for(StringIO.new(bytes)) == type
        { image_type: type, image_base64: Base64.strict_encode64(bytes) }
      end

      def initialize(files, id, digest)
        raise MediaUpload::Invalid if files.sum(&:size) > LIMIT
        @files = files.map { |file| normalize(file) }
        return if files.empty?

        key = Rails.application.key_generator.generate_key("complaint upload replay v1", 32)
        @marks = @files.each_with_index.map do |file, index|
          type = MediaUpload.new(file, as: :content_image).validate!.content_type
          input = [ id, digest, index, type, Digest::SHA256.file(file.tempfile.path).hexdigest ]
          OpenSSL::HMAC.hexdigest("SHA256", key, input.to_json)
        end
      end

      # Complaint.request! replays by key alone. Reject a replaced, omitted
      # or reordered image even if the file names and image count match.
      def verify!(order, item, replay:)
        attachments = self.class.attachments(order, item)
        raise Mismatch unless attachments.size == files.size
        attachments.each_with_index do |attachment, index|
          blob = attachment.blob
          if replay
            raise Mismatch unless blob.metadata["complaint_input"] == @marks[index]
          else
            raise Mismatch if blob.metadata.key?("complaint_input")
            Order.no_touching { blob.update!(metadata: blob.metadata.merge("complaint_input" => @marks[index])) }
          end
        end
      end

      def inspect = "#<Api::MiniProgram::ComplaintProofs>"

      private

      # WeChat may use a temporary filename. Detect the extension only in
      # that case; the official uploader still validates type and decoding.
      def normalize(file)
        return file unless [ "", ".tmp" ].include?(File.extname(file.original_filename.to_s).downcase)
        extension = MediaUpload::IMAGES.key(Marcel::MimeType.for(file.tempfile))
        file.tempfile.rewind
        extension ? file.dup.tap { |copy| copy.original_filename = "photo.#{extension}" } : file
      end
    end
  end
end
