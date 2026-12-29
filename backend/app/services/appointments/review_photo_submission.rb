module Appointments
  # An uploaded file never grants access to a review. Only the original
  # transaction may resolve the numbered positions and attach the new files.
  class ReviewPhotoSubmission
    class Changed < StandardError; end
    RECEIPT = "review_submission_v1"

    # The original services authorize once before preparing the uploads and
    # again on attachment. Verify both transactions, leaving image conversion
    # outside their locks. A bad receipt must abort the attachment transaction.
    module Verification
      attr_writer :check

      def transaction(**options)
        super do |user, proof|
          if @check
            @check.call { yield user, proof }
          else
            yield user, proof
          end
        end
      end
    end

    class Buyer < MiniProgramRole::BuyerSession
      include Verification
    end

    class Staff < MiniProgramRole::StaffSession
      include Verification
    end

    def initialize(app:, token:, role_version:, kind:, number:, body:, files:)
      @kind, @number, @body, @files = kind, number, body, files
      raise Patients::Denied unless @kind.in?(%i[buyer staff appeal])
      @session = (buyer? ? Buyer : Staff).new(app: app, token: token, role_version: role_version)
      @id = @session.transaction do |user, _|
        scope = Order.appointments.where(order_no: number)
        scope = buyer? ? scope.where(user_id: user.id) : scope.where.not(user_id: user.id)
        scope.pick(:id) || raise(Patients::Denied)
      end
    end

    # The worker gets position counts and correction hints only. The author
    # cannot read back internal text, image contents, or attachment references.
    def correction
      raise Patients::Denied unless @kind == :staff
      authorized do |row|
        raise Changed if row.persisted? && row.status != 2
        review_summary(row)
      end
    end

    def submit!
      existing = authorized do |row|
        if appeal?
          @reason = Change.note(@body.fetch("reason"))
          prepare_appeal(row)
        else
          @key = Checkout.fingerprint(@body.fetch("key"))
          @text = @body["content"]&.strip.presence
          prepare_review(row)
        end
      end
      return existing if existing

      # Report the same denial for another person's order even when the
      # supplied file is malformed. Never process it before checking the round.
      prepare_files!
      @session.check = method(:verify_transaction)
      result = if appeal?
        ReviewAppeal.request!(@session, @id, review_id: @body.fetch("review_id"), version: original_version,
          reason: @reason, photos: @files)
      else
        Reviews.submit!(@session, @id, direction: direction, version: original_version, key: @body.fetch("key"),
          rating: @body.fetch("rating"), content: @text, photos: @files, keep: @kept.pluck("id"))
      end
      raise Changed unless @receipt && result == @verified
      @receipt
    end

    private

    def buyer? = @kind == :buyer
    def appeal? = @kind == :appeal
    def direction = @kind == :staff ? 2 : 1
    def original_version = @body.fetch("review_version")
    def order_version = @body.fetch("version")

    def prepare_files!
      raise MediaUpload::Invalid if @files.sum(&:size) > MediaUpload::PURPOSES.fetch(:content_image).fetch(:limit)
      @fingerprints = @files.map do |file|
        if [ "", ".tmp" ].include?(File.extname(file.original_filename.to_s).downcase)
          extension = MediaUpload::IMAGES.key(Marcel::MimeType.for(file.tempfile))
          file.tempfile.rewind
          file.original_filename = "proof.#{extension}" if extension
        end
        MediaUpload.new(file, as: :content_image).validate!
        Digest::SHA256.file(file.tempfile.path).hexdigest
      end
    end

    def authorized
      ReviewOrigin.with_session(@session, @id, buyer? ? 1 : 2) do |origin, actor|
        @owner = actor.id
        @parties = [ origin.taker_id, origin.worker_id ]
        order = origin.order
        check_target!(order)
        row = appeal? ? persisted_review!(order) : origin
        validate!(row)
        yield row
      end
    end

    def check_target!(order)
      raise Patients::Denied unless order.order_no == @number &&
        (buyer? ? order.user_id == @owner : order.assignment["attempt_no"] == @body.fetch("attempt_no"))
    end

    def persisted_review!(order)
      row = Review.lock("FOR UPDATE NOWAIT").find_by!(order_id: order.id, direction: direction)
      row.association(:order).target = order
      raise Patients::Denied unless [ row.taker_id, row.worker_id ] == @parties
      row
    end

    def validate!(row)
      return if row.new_record? && row.control.nil?
      control = row.control
      raise Changed unless row.persisted? && control.is_a?(Hash) && control["edits"].in?([ 0, 1 ]) &&
        (history = control["history"]).is_a?(Array) && history.size == row.version &&
        history.each_with_index.all? { |entry, i| entry.is_a?(Hash) && entry["version"].eql?(i + 1) && entry["key"].is_a?(String) } &&
        history.pluck("key").uniq.size == history.size && row.valid?
      if control.key?("appeals")
        appeals = control["appeals"]
        raise Changed unless appeals.is_a?(Hash) && appeals.size == 1 && appeals.values.first.is_a?(Hash)
      end
      check_photos!(row.current)
    end

    def check_photos!(item)
      photos, checks = item.values_at("photos", "checks")
      raise Changed unless photos.is_a?(Array) && checks.is_a?(Hash)
      raise Changed unless photos.all? do |photo|
        photo.is_a?(Hash) && photo["id"].is_a?(Integer) && photo["id"].positive? && photo["key"].is_a?(String)
      end
      ids = photos.pluck("id")
      parts = ids.map { |id| "photo:#{id}" }
      parts << "text" if item["content"]
      result = checks.value?("reject") ? 2 : (checks.value?("pending") ? 0 : 1)
      raise Changed unless ids.uniq == ids && checks.keys.sort == parts.sort && item["result"] == result &&
        checks.values.all? { |value| value.in?(%w[pending reject pass]) }
      photos
    end

    def prepare_review(row)
      history = row.control&.fetch("history") || []
      replay = history.last&.fetch("key") == @key
      if replay
        raise Changed unless original_version + 1 == row.version && order_version < row.order.lock_version
      else
        raise Changed unless history.size == original_version && row.order.lock_version == order_version &&
          history.none? { |previous| previous["key"] == @key } && (buyer? || history.empty? || row.status == 2)
      end

      previous = history[original_version - 1] if original_version.positive?
      photos = previous ? check_photos!(previous) : []
      raise Changed unless photos.size == @body.fetch("photo_count")
      @kept = @body.fetch("keep").map do |position|
        photo = photos.fetch(position - 1)
        raise Changed if previous["checks"]["photo:#{photo['id']}"] == "reject"
        photo
      end
      if @kept.any?
        ids = @kept.pluck("id")
        raise Changed unless @kept.all? do |photo|
          history.first(original_version).any? do |entry|
            entry["key"] == photo["key"] && entry["photos"].is_a?(Array) && entry["photos"].include?(photo)
          end
        end
        attached = row.photos_attachments.where(id: ids).joins(:blob)
        raise Changed unless attached.where(active_storage_blobs: { content_type: "application/octet-stream", filename: "proof.bin" }).count == ids.size
      end
      review_receipt(row, replay: true) if replay
    end

    def prepare_appeal(row)
      raise Patients::Denied unless row.id == @body["review_id"]
      if row.appeal
        raise Changed unless order_version < row.order.lock_version
        return appeal_receipt(row, replay: true)
      end
      raise Changed unless row.public? && row.version == original_version && row.order.lock_version == order_version
      nil
    end

    def verify_transaction
      order = Order.appointments.lock("FOR UPDATE NOWAIT").find(@id)
      check_target!(order)
      raise Changed unless order.lock_version == order_version && ReviewOrigin.parties(order) == @parties
      result = yield
      if result.is_a?(Array)
        klass = appeal? ? AppealPhoto : ReviewPhoto
        raise Changed unless result.size == @files.size && result.all? { |file| file.is_a?(klass) }
      else
        row = persisted_review!(order.reload)
        validate!(row)
        raise Changed unless order.lock_version == order_version + 1 && result.is_a?(Hash)
        @receipt = appeal? ? appeal_receipt(row, result: result) : review_receipt(row, result: result)
        @verified = result.deep_dup
      end
      result
    end

    def review_receipt(row, result: nil, replay: false)
      photos = row.current.fetch("photos")
      added = photos.drop(@kept.size)
      raise Changed unless row.version == original_version + 1 && row.current["key"] == @key &&
        row.rating == @body.fetch("rating") && row.read(row.content, "text") == @text &&
        photos.take(@kept.size) == @kept && added.size == @files.size && added.all? { |photo| photo["key"] == @key }
      unless replay
        raise Changed unless result.values_at(:id, :version, :status) == [ row.id, row.version, row.label ]
        if buyer?
          raise Changed unless result.values_at(:rating, :content, :photos) == [ row.rating, @text, photos.pluck("id") ]
        end
      end
      verify_uploads!(row, added.pluck("id"), replay)
      summary = review_summary(row)
      raise Changed unless replay || result[:issues] == summary[:issues]
      summary
    end

    def review_summary(row)
      issues = []
      photos = []
      if row.persisted?
        photos = row.current.fetch("photos")
        checks = row.current.fetch("checks")
        issues << "文字" if checks["text"] == "reject"
        photos.each_with_index { |photo, i| issues << "第 #{i + 1} 张图片" if checks["photo:#{photo['id']}"] == "reject" }
      end
      reference(row).merge(review_version: row.persisted? ? row.version : 0, status: row.persisted? ? row.label : nil,
        photo_count: photos.size, issues: issues)
    end

    def reference(row)
      base = { number: @number, version: row.order.lock_version }
      buyer? ? base : base.merge(attempt_no: @body.fetch("attempt_no"))
    end

    def appeal_receipt(row, result: nil, replay: false)
      claim = row.appeal || raise(Changed)
      no = claim["no"]
      ids = claim["attachment_ids"]
      raise Changed unless no.is_a?(String) && BusinessNumber::FORMAT.match?(no) && row.control["appeals"].keys == [ no ] &&
        row.id == @body["review_id"] && claim["applicant_id"] == @owner && claim["version"] == original_version &&
        claim["status"].in?(%w[pending processing closed]) && ids.is_a?(Array) && ids.size == @files.size &&
        row.read(claim.fetch("reason"), "appeal/#{no}", original_version) == @reason
      fields = %w[no version status attachment_ids]
      raise Changed unless replay || result.values_at(*fields) == claim.values_at(*fields)
      verify_uploads!(row, ids, replay)
      reference(row).merge(review_id: row.id, review_version: original_version, no: no, status: claim["status"], photo_count: ids.size)
    end

    # A service can replay an earlier key or claim without inspecting its new
    # files. Bind the exact request to each new private blob. Legacy metadata
    # cannot establish a replay. Keep-only retries require the immediate version.
    def verify_uploads!(row, ids, replay)
      if ids.empty?
        raise Changed unless row.order.lock_version == order_version + 1
        return
      end
      prepare_files! if replay
      attachments = appeal? ? row.appeal_photos_attachments : row.photos_attachments
      originals = attachments.where(id: ids).includes(:blob).index_by(&:id)
      raise Changed unless originals.size == ids.size
      key = Rails.application.key_generator.generate_key("review uploads v1", 32)
      scope = [ @kind, @id, @owner, @parties, row.id, @key, order_version, original_version, @body["keep"], @fingerprints ]
      ids.each_with_index do |id, i|
        blob = originals.fetch(id).blob
        raise Changed unless blob.content_type == "application/octet-stream" && blob.filename.to_s == "proof.bin"
        tag = OpenSSL::HMAC.hexdigest("SHA256", key, [ scope, id, blob.id, i ].to_json)
        if replay
          stored = blob.metadata[RECEIPT]
          raise Changed unless stored.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(stored, tag)
        else
          raise Changed if blob.metadata.key?(RECEIPT)
          blob.update!(metadata: blob.metadata.merge(RECEIPT => tag))
        end
      end
    end
  end
end
