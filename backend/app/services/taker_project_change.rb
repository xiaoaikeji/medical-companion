class TakerProjectChange < TakerChange
  class Invalid < StandardError; end

  def actions(service)
    changes = [ @record.blocked?(service.id) ? "unblock" : "block" ]
    if @record.approved?(service.id)
      changes << "revoke"
    elsif service.rules["manual_approval_required"] && service.enabled? && @record.status.in?([ 1, 4 ])
      changes << "grant"
    end
    changes
  end

  def token(action, service, review)
    ticket(:project_change, action, service.id, review.fingerprint)
  end

  def apply!(input)
    authorized_transaction do |admin, access|
      review = TakerReview.new(@record, access, lock: true)
      service = review.projects.find { |item| item.id == Directory.id(input[:service_id]) }
      action = input[:operation]
      unless service && actions(service).include?(action) &&
          valid_ticket?(input[:token], :project_change, action, service.id, review.fingerprint)
        raise Conflict, STALE
      end

      reason = input[:reason].to_s.strip
      raise Invalid, "请填写操作原因" if reason.blank?
      if reason.match?(%r{https?://|/rails/active_storage/|\d{8,}|(?:\d[ ()-]?){11,}|\S+@\S+\.\S+}i)
        raise Invalid, "原因中请勿填写联系方式、证件号码或附件地址"
      end
      field = action.in?(%w[grant revoke]) ? "approved_service_ids" : "blocked_service_ids"
      ids = Array(@record.audit[field])
      adding = action.in?(%w[grant block])
      updated = adding ? ids | [ service.id ] : ids - [ service.id ]
      @record.update!(audit: @record.audit.merge(field => updated))
      Log.record!(actor: admin, category: "personnel", action: "taker.#{action}", target: @record,
        details: { service_id: service.id, service_name: service.name, reason: reason, before: !adding, after: adding })
    end
  end
end
