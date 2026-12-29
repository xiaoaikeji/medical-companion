class AccountClosure
  # The caller holds all current bindings in ID order, then the owner.
  # Settlement can lock in the opposite order. A busy row means re-read.
  class Clearance
    NOWAIT = "FOR UPDATE NOWAIT"
    PROFILE = %w[device_model operating_system first_ip region last_area_id subscriptions cancellation_request].freeze

    def initialize(owner, bindings)
      @owner, @bindings = owner, bindings
      @id = owner.id
      raise ActiveRecord::RecordNotFound unless UserApp.where(user_id: @id).order(:id).ids == bindings.map(&:id)

      @people = Taker.where(user_id: @id).order(:id).lock(NOWAIT).to_a
      @orders = Order.where(<<~SQL, id: @id, ref: @id.to_s, people: @people.map(&:id)).order(:id).lock(NOWAIT).pluck(:id)
        user_id = :id OR taker_id IN (:people) OR details->>'commission_payee_id' = :ref OR
        details#>>'{assignment,taker_user_id}' = :ref OR details#>>'{cancellation,taker_user_id}' = :ref OR
        details#>>'{assignment,coordination,taker_user_id}' = :ref OR checkout->>'worker_user_id' = :ref
      SQL
      [ Withdrawal, Coupon, PassPurchase, MembershipRecord, Patient ].each do |model|
        model.where(user_id: @id).order(:id).lock(NOWAIT).pluck(:id)
      end
      PassCard.where(holder_id: @id).order(:id).lock(NOWAIT).pluck(:id)
      @notifications = Notification.where(subject_type: "User", subject_id: @id).order(:id).lock(NOWAIT).to_a
    end

    # A historical done request by itself cannot prove closure. Conversely,
    # the final recheck must not treat the matching terminal receipt as debt.
    def settled?(receipt)
      return false unless receipt&.matches?(@owner) && safe? && @owner.points.zero? &&
        @owner.login_profile.keys == [ "cancellation_request" ]
      result = AccountCancellationCheck.new(@owner).summary
      result.dig(:progress, :request_status) == "done" &&
        result[:issues] == [ { code: "request_unknown", level: "review", count: 1, numbers: [] } ]
    end

    def safe?
      # No approved retention or disposal policy for linked clinical documents,
      # staff dossiers or transactional snapshots. Leave these untouched.
      return false if @people.any? || @orders.any? || Patient.exists?(user_id: @id) ||
        @owner.avatar_url.present? || ActiveStorage::Attachment.exists?(record_type: "User", record_id: @id) ||
        @notifications.any? { |row| !known_notice?(row) }
      return false unless (@owner.login_profile.keys - PROFILE).empty? && subscriptions?
      return false unless @bindings.all? { |binding| supported?(binding) }
      ids = @bindings.map(&:id)
      !OfficialAccountFan.exists?(user_app_id: ids) && !Notification.exists?(subject_type: "UserApp", subject_id: ids)
    end

    private

    def known_notice?(row)
      row.status.in?(%w[pending sent failed]) && row.response_data.is_a?(Hash) &&
        row.results.is_a?(Array) && row.results.all?(Hash) && !row.uncertain?
    end

    def supported?(binding)
      binding.provider == "wechat" && binding.app&.app_type == "mini_program" &&
        binding.sessions.all? { |digest, time| digest.match?(/\A[0-9a-f]{64}\z/) && time.is_a?(Integer) } &&
        (binding.role_sessions.keys - binding.sessions.keys).empty? &&
        binding.role_sessions.values.all? do |entry|
          entry.is_a?(Hash) && entry.keys.sort == %w[revision worker] &&
            entry["revision"].is_a?(String) && MiniProgramRole::VERSION.match?(entry["revision"]) &&
            (entry["worker"].nil? || (entry["worker"].is_a?(Array) && entry["worker"].size == 3 &&
              entry["worker"].all? { |n| n.is_a?(Integer) && n >= 0 }))
        end
    end

    def subscriptions?
      subscriptions = @owner.login_profile.fetch("subscriptions", {})
      subscriptions.is_a?(Hash) && subscriptions.all? do |id, templates|
        @bindings.any? { |binding| binding.id.to_s == id } && templates.is_a?(Hash) && templates.all? do |name, grant|
          name.present? && grant.is_a?(Hash) && grant.keys.sort == %w[active grants remaining] &&
            [ true, false ].include?(grant["active"]) && grant["remaining"].is_a?(Integer) && grant["remaining"] >= 0 &&
            grant["grants"].is_a?(Array) && grant["grants"].all? { |key| key.is_a?(String) && key.present? }
        end
      end
    end
  end
end
