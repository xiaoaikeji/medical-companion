class TakerDecision < TakerChange
  class Invalid < StandardError; end

  REASONS = { "decline" => "驳回", "suspend" => "停用", "restore" => "恢复" }.freeze

  def token(action, review)
    ticket(:personnel_review, action, review.fingerprint)
  end

  def apply!(input)
    action = input[:decision]
    authorized_transaction do |admin, access|
      review = TakerReview.new(@record, access, lock: true)
      destination = review.transitions[action]
      raise Conflict, STALE unless destination && valid_ticket?(input[:token], :personnel_review, action, review.fingerprint)

      if action.in?(%w[admit restore]) && input[:verified] != "1"
        raise Invalid, "请确认已完成复核"
      end
      reason = validate_reason(action, input[:reason])
      from = @record.status
      audit = @record.audit.except("reason")
      if action.in?(%w[admit decline])
        audit.merge!("reviewer_id" => admin.id, "reviewed_at" => Time.current.iso8601(6))
      end
      audit["reason"] = reason if action.in?(%w[decline suspend])
      @record.update!(status: destination, audit: audit)
      Log.record!(actor: admin, category: "personnel", action: "taker.#{action}", target: @record,
        details: { before_status: from, after_status: destination, reason: reason }.compact)
    end
  end

  private

  def validate_reason(action, raw)
    return unless (label = REASONS[action])

    reason = raw.to_s.strip
    raise Invalid, "请填写#{label}原因" if reason.blank?
    if reason.match?(%r{https?://|/rails/active_storage/|\d{8,}|(?:\d[ ()-]?){11,}|\S+@\S+\.\S+}i)
      raise Invalid, "原因中请勿填写联系方式、证件号码或附件地址"
    end
    reason
  end
end
