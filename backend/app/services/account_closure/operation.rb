class AccountClosure
  class Operation
    def initialize(app, owner, identity, bindings, version)
      @app, @owner, @identity, @bindings, @version = app, owner, identity, bindings, version
      @clearance = Clearance.new(owner, bindings)
    end

    def inspect = "#<AccountClosure::Operation>"

    def intent(report)
      @check = report.fetch(:check)
      @coupons = report.fetch(:free_coupons)
      @points = @check.dig(:benefits, :available_points)
      step = report.fetch(:next_step)
      if step.in?(%w[review_benefits unavailable])
        step = eligible? ? "confirm" : "support"
      end
      @confirmation = digest(report[:confirmation]) if step == "confirm"
      { check: @check, free_coupons: @coupons, next_step: step, confirmation: @confirmation,
        requires_waiver: step == "confirm" && (@coupons.any? || @points.positive?) }
    end

    def match!(input)
      raise Changed unless @confirmation && ActiveSupport::SecurityUtils.secure_compare(@confirmation, input.fetch("confirmation")) &&
        input["coupon_ids"] == @coupons.pluck(:id) && input["points"] == @points &&
        input["waive_free_benefits"] == (@coupons.any? || @points.positive?)
    end

    # The provider owns the one-time code. Only a fresh exchange for this
    # exact original identity reaches the transaction that consumes it.
    def close!(input, provider, proof)
      match!(input)
      provider.check_credentials!(@app, proof)
      raise Unverified unless proof.openid == @identity.openid &&
        (@identity.unionid.blank? || @identity.unionid == proof.unionid)
      now = Time.current.floor(6)
      ids = @coupons.pluck(:id)
      receipt = AccountClosure.create!(user: @owner, user_app: @identity, number: BusinessNumber.generate(now),
        points: @points, coupon_ids: ids, created_at: now)
      ledger = Points::Ledger.new(@owner)
      ledger.expire!
      ledger.waive_on_closure!(receipt) if @points.positive?
      rows = Coupon.where(user_id: @owner.id, state: "available").where("expires_at > ?", Time.current.floor(6))
      raise Changed unless rows.order(:id).ids == ids && rows.where(id: ids).update_all(state: "closed", updated_at: now) == ids.size
      raise Changed unless AccountCancellationCheck.new(@owner.reload).summary.fetch(:screen) == "none_seen"

      @bindings.each { |binding| binding.update!(sessions: {}, role_sessions: {}) }
      request = { no: receipt.number, status: "done", requested_at: now.utc.iso8601(6) }
      # No assignment through the generic profile or administrative status path.
      count = User.where(id: @owner.id, status: "active", session_version: @owner.session_version,
        balance: 0, frozen_balance: 0, points: 0).update_all(status: "cancelled", session_version: @owner.session_version + 1,
          login_profile: { cancellation_request: request }, nickname: nil, mobile: nil, mobile_verified_at: nil,
          last_login_at: nil, updated_at: now)
      raise Changed unless count == 1 && receipt.matches?(@owner.reload)
      Log.record!(action: "account.cancelled", category: "account", source: "user", actor: @owner, target: receipt)
      { number: receipt.number, status: "cancelled", cancelled_at: now.utc.iso8601(3) }
    end

    private

    def eligible?
      @check.dig(:progress, :request_status).in?(%w[none rejected]) && @check[:screen].in?(%w[none_seen needs_waiver]) &&
        @coupons.is_a?(Array) && @points.is_a?(Integer) && @points.between?(0, Points::MAX) &&
        @clearance.safe? && !AccountClosure.exists?(user_id: @owner.id)
    end

    def digest(selection)
      context = [ @app.id, @app.appid, @identity.id, @owner.id, @owner.session_version, @version,
        @bindings.map { |row| [ row.id, row.status, row.unionid ] }, @owner.login_profile["cancellation_request"],
        @check, @coupons, selection, Points::Book.read(@owner).revision(Points::Settings.current) ]
      # Even two valid histories can have identical counters and updated_at.
      if @owner.login_profile.key?("subscriptions")
        context << Appointments::Checkout.fingerprint(@owner.login_profile.fetch("subscriptions").to_json)
      end
      verifier = Rails.application.message_verifier("mini-program/cancel-both-roles-v1")
      Appointments::Checkout.fingerprint(verifier.generate(Appointments::Checkout.fingerprint(context.to_json)))
    end
  end
end
