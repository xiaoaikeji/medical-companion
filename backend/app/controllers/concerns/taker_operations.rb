module TakerOperations
  extend ActiveSupport::Concern

  def account
    raise ActiveRecord::RecordNotFound if @taker.user_id
    return unless request.post?

    @number = params.expect(binding_form: [ :number ])[:number].to_s.strip
    @candidate = TakerBinding.find_account(user_access, @number)
    if !@candidate
      flash.now[:alert] = "未找到可绑定的微信用户，请核对 8 位用户编号和账号状态。"
    elsif Taker.live.exists?(user_id: @candidate.id)
      flash.now[:alert] = TakerBinding::OCCUPIED
    else
      @token = TakerBinding.new(current_admin, @taker).confirmation(@candidate)
    end
  end

  def bind_account
    TakerBinding.new(current_admin, @taker).bind!(params.expect(binding_form: %i[account_id token verified]))
    redirect_to admins_taker_path(@taker, @context), notice: "已绑定本人账号，入驻状态不变。", status: :see_other
  rescue TakerChange::Conflict, ActiveRecord::ActiveRecordError => e
    message = e.is_a?(TakerChange::Conflict) ? e.message : "未能绑定，请重新核对。"
    redirect_to admins_taker_path(@taker, @context), alert: message, status: :see_other
  end

  def qualification
    load_qualification
    load_handlers
    @token = @operation.token
  end

  def submit_skill
    load_qualification
    input = params.expect(qualification: [ :token, :expiry_date, :expiry_time, :effective, proofs: [] ])
    @expiry_date, @expiry_time = input.values_at(:expiry_date, :expiry_time)
    input[:expires_at] = "#{@expiry_date}T#{@expiry_time}" if @expiry_date.present? || @expiry_time.present?
    @operation.submit!(input)
    redirect_to admins_taker_path(@taker, @context), notice: @item.manual? ? "已提交，等待审核。" : "已登记，免审通过。", status: :see_other
  rescue TakerChange::Conflict, TakerQualification::Invalid, MediaUpload::Invalid, MediaUpload::Failed, ActiveRecord::ActiveRecordError => e
    qualification_error(e)
  end

  def review_skill
    load_qualification
    input = params.expect(qualification: %i[token decision verified reason])
    @review_decision = input[:decision].presence_in(%w[approve reject])
    @reason = input[:reason]
    @operation.review!(input)
    redirect_to admins_taker_path(@taker, @context), notice: "已保存本项审核结果，入驻状态不变。", status: :see_other
  rescue TakerChange::Conflict, TakerQualification::Invalid, MediaUpload::Invalid, ActiveRecord::ActiveRecordError => e
    qualification_error(e)
  end

  def proof
    load_qualification
    id = Directory.id(params[:proof_id])
    download = params[:download] == "1"
    type, data = @operation.read!(id, download: download)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
    send_data data, type: type, disposition: download ? "attachment" : "inline",
      filename: "proof.#{MediaUpload::IMAGES.key(type)}"
  rescue MediaUpload::Invalid, ActiveRecord::RecordNotFound
    head :not_found
  rescue TakerChange::Conflict, ActiveRecord::ActiveRecordError
    head :service_unavailable
  end

  private

  def load_qualification
    @skill = Skill.find(Directory.id(params[:skill_id]))
    @item = @taker.taker_skills.find_or_initialize_by(skill: @skill)
    raise ActiveRecord::RecordNotFound if @item.new_record? && !@skill.enabled?

    @operation = TakerQualification.new(current_admin, @taker, @item)
    @item_context = @context.merge(skill_id: @skill.id)
    if params[:via] == "history" && @item.persisted?
      @item_context[:via] = "history"
      @context = @context.merge(anchor: "review-history")
    end
  end

  def load_handlers
    handler_ids = @item.history.filter_map { |event| event["actor_id"] || event["reviewer_id"] }
    @handlers = Admin.where(id: handler_ids).select(:id, :name, :username).index_by(&:id).transform_values(&:display_name)
  end

  def qualification_error(error)
    if error.is_a?(TakerChange::Conflict)
      redirect_to admins_taker_path(@taker, @context), alert: error.message, status: :see_other
    else
      message = error.is_a?(ActiveRecord::ActiveRecordError) ? "本项未保存，请核对后重试。" : error.message
      if @review_decision && @item.reviewable?
        @review_error = message
      else
        flash.now[:alert] = params.dig(:qualification, :proofs).present? ? "#{message}。请重新选择证明图片。" : message
      end
      load_handlers
      @token = params.dig(:qualification, :token)
      render :qualification, status: :unprocessable_content
    end
  end
end
