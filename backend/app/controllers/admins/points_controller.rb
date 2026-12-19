module Admins
  class PointsController < BaseController
    before_action :load_account
    rescue_from Points::Denied, with: -> { head :forbidden }
    rescue_from Points::Mismatch, with: ->(error) { render plain: error.message, status: :conflict }
    rescue_from Points::Conflict, with: :conflict

    def index
      @book = Points::Book.read(@user)
      @can_adjust = Points.allowed?(current_admin, user_access, :adjust, @user)
      @filters = params.permit(:origin, :kind, :number).to_h.compact_blank
      # Page only through the verified snapshot, even if a later operation has just committed.
      rows = PointOperation.where(user_id: @user.id, id: ..(@book.operations.keys.last || 0))
      @origins = rows.where.not(appid: nil).distinct.order(:appid).pluck(:appid).index_by(&:itself)
      rows = rows.where(appid: @filters[:origin]) if @filters[:origin]
      rows = rows.where(kind: @filters[:kind]) if @filters[:kind]
      if @filters[:number]
        value = @filters[:number].strip.first(100)
        matches = rows.where(number: value)
        matches = matches.or(rows.where(id: value)) if value.match?(/\A[1-9]\d{0,17}\z/)
        rows = matches
      end
      @pagy, @operations = pagy(rows.order(id: :desc).preload(:entries))
    end

    def new
      @book = Points::Book.read(@user)
      @adjustment = Points::Adjustment.new(direction: "manual_add")
      @form_token = sign({ key: SecureRandom.uuid, revision: revision }, :edit)
    end

    def preview
      @form_token = params[:form_token]
      data = verify(@form_token, :edit)
      @book = Points::Book.read(@user)
      raise Points::Conflict unless data[:revision] == revision

      @adjustment = Points::Adjustment.new(params.expect(adjustment: %i[amount direction remark correction_id]))
      return render :new, status: :unprocessable_content unless @adjustment.check(@book)

      @confirm_token = sign(data.merge(@adjustment.attributes), :confirm)
      render :new
    end

    def create
      data = verify(params[:confirm_token], :confirm)
      op = Points::Ledger.new(@user).adjust!(actor: current_admin, **data)
      redirect_to admins_user_points_path(@user, back: @back), notice: "调整已入账，操作 ##{op.id}", status: :see_other
    rescue ActiveRecord::RecordNotSaved, ActiveRecord::StatementInvalid, ActiveRecord::RecordInvalid
      @book = Points::Book.read(@user)
      return conflict(Points::Conflict.new) unless data && data[:revision] == revision

      @adjustment = Points::Adjustment.new(data.slice(:amount, :direction, :remark, :correction_id))
      @confirm_token = params[:confirm_token]
      flash.now[:alert] = "保存失败，请核对后重试原操作"
      render :new, status: :unprocessable_content
    rescue Points::Denied, Points::Mismatch
      raise
    rescue Points::Error => error
      conflict(error)
    end

    private

    def load_account
      return head :not_found unless Points.enabled?

      @user = user_access.users.find(params[:user_id])
      action = action_name == "index" ? :read : :adjust
      return head :forbidden unless Points.allowed?(current_admin, user_access, action, @user)
      return head :not_acceptable unless request.negotiate_mime([ Mime[:html] ])

      @back = params.permit(back: %i[page status follow_status app_id q]).to_h.fetch("back", {})
      @back = {} unless @back.is_a?(Hash)
      @back.delete("q") if !user_access.mobile? && @back["q"].to_s.match?(/(?:[0-9][ ()-]*){11}/)
      if @back["app_id"] && !user_access.apps.exists?(id: @back["app_id"])
        @back.delete("app_id")
      end
    end

    def revision = @book.revision(Points::Settings.current)
    def verifier = Rails.application.message_verifier(:point_adjustment)
    def purpose(step) = "points/#{step}/#{current_admin.id}/#{@user.id}"
    def sign(data, step) = verifier.generate(data, purpose: purpose(step), expires_in: 15.minutes)

    def verify(token, step)
      data = verifier.verified(token, purpose: purpose(step)) if token.is_a?(String)
      raise Points::Conflict unless data.is_a?(Hash)

      data.symbolize_keys
    end

    def conflict(error)
      @book = Points::Book.read(@user)
      @conflict = error.message.presence unless error.message == error.class.name
      @conflict ||= "信息已变化或确认已过期，请刷新后重新核对"
      render :new, status: :conflict
    end
  end
end
