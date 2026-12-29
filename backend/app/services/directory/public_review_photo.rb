module Directory
  # The catalog has already locked the eligible person and the published
  # revision. A rating or an approved text alone cannot make a photo public.
  class PublicReviewPhoto
    DIGEST = /\A[0-9a-f]{64}\z/

    def initialize(row, person, area, app)
      @row, @person, @area, @app = row, person, area, app
    end

    def count = approved_ids.size

    def read!(position)
      ids = approved_ids
      raise ActiveRecord::RecordNotFound unless position.is_a?(Integer) && position.between?(1, ids.length)
      result = Appointments::Reviews.public_photo(@row.id, version: @row.version, attachment_id: ids.fetch(position - 1))
      raise Patients::Denied unless result.is_a?(Array) && result.size == 2
      type, bytes = result
      raise Patients::Denied unless MediaUpload::IMAGES.value?(type) && bytes.is_a?(String) &&
        bytes.bytesize.between?(1, MediaUpload::PURPOSES.fetch(:content_image).fetch(:limit)) &&
        Marcel::MimeType.for(StringIO.new(bytes)) == type
      { id: @person.id, area_id: @area.id, review_id: @row.id, version: @row.version,
        position: position, photo_count: ids.length, content_type: type, base64: Base64.strict_encode64(bytes) }
    rescue MediaUpload::Invalid, MediaUpload::Failed, ActiveStorage::Error, KeyError, ArgumentError, TypeError, IOError, SystemCallError
      raise Patients::Denied
    end

    private

    def approved_ids
      order = @row.order
      return [] unless @app && order.app_id == @app.id && order.area_id == @area.id &&
        order.source.values_at("platform", "appid") == [ @app.provider, @app.appid ] &&
        @row.public? && @row.taker_id == @person.id && @row.worker_id == @person.user_id
      control = @row.control
      history = control.fetch("history")
      return [] unless !control["hidden"] && control["version"].eql?(@row.version) && history.is_a?(Array) &&
        history.size == @row.version && history.each_with_index.all? { |item, i| item.is_a?(Hash) && item["version"].eql?(i + 1) }

      item = @row.current
      photos, checks, receipts = item.values_at("photos", "checks", "receipts")
      return [] unless digest?(item["key"]) && item["result"].eql?(1) && item["published_at"].present? && photos.is_a?(Array) && photos.any? &&
        checks.is_a?(Hash) && receipts.is_a?(Hash) && @row.valid? &&
        Appointments::ReviewOrigin.parties(order) == [ @person.id, @person.user_id ]
      ids = photos.map do |photo|
        return [] unless photo.is_a?(Hash) && photo["id"].is_a?(Integer) && photo["id"].positive? &&
          digest?(photo["key"]) && history.any? { |source|
            source["key"] == photo["key"] && source["photos"].is_a?(Array) && source["photos"].include?(photo)
          }
        photo["id"]
      end
      parts = ids.map { |id| "photo:#{id}" }
      parts << "text" if @row.content
      return [] unless ids.uniq == ids && checks.keys.sort == parts.sort && receipts.keys.sort == parts.sort &&
        parts.all? { |part| checks[part] == "pass" && digest?(receipts[part]) } &&
        (ids - @row.photos_attachments.map(&:id)).empty?
      ids
    rescue Patients::Denied, ActiveRecord::RecordNotFound, KeyError, ArgumentError, TypeError, NoMethodError
      []
    end

    def digest?(value) = value.is_a?(String) && DIGEST.match?(value)
  end
end
