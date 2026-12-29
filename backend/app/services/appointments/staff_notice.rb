module Appointments
  # The same confirmed worker can use more than one WeChat mini program.
  # One business node chooses one subscription, independently of the buyer.
  class StaffNotice
    Subscriptions = Notifications::StaffSubscriptions
    Settings = Subscriptions::Settings
    Ledger = Subscriptions::Ledger
    Unavailable = Subscriptions::Unavailable
    Route = Data.define(:identity, :binding, :ledger, :grant)

    def initialize(order, event, key, user_id)
      @order, @event, @key, @user_id = order, event, key, user_id
    end

    # InvitationNotice holds the original order lock. Check the business
    # node before selecting a route so a second application cannot resend.
    def queue
      existing = original
      return existing if existing
      return :pending if skipped?
      Notification.transaction(requires_new: true) do
        verify!
        route = choose || raise(Unavailable)
        row = Notifications.dispatch(event: @key, subject: @order, target: target(route),
          messages: [ message(route) ], idempotency_key: node)
        route.ledger.reserve!(route.grant, row)
        row
      end
    rescue Unavailable, KeyError, TypeError, ArgumentError
      unless skipped?
        Log.record!(source: "job", category: "notification", action: "notification.staff_skipped", target: @order,
          correlation_id: node, details: { event_id: @event.id, event: @key, reason: "人员提醒未启用、授权不足或事项已变化" })
      end
      :pending
    end

    def self.route!(row)
      Order.uncached do
        Order.transaction do
          proof = row.payload.dig("target", "staff_notice")
          raise Unavailable unless row.subject_type == "Order" && Subscriptions::EVENTS.include?(row.event) && proof.is_a?(Hash)
          order = Order.appointments.lock.find(row.subject_id)
          event = Log.find_by!(id: proof.fetch("event_id"), target_type: "Order", target_id: order.id, category: "appointment")
          new(order, event, row.event, proof.fetch("user_id")).recheck!(row, proof)
        end
      end
    rescue ActiveRecord::RecordNotFound, KeyError, TypeError, ArgumentError
      raise Unavailable
    end

    def recheck!(row, proof)
      verify!
      raise Unavailable unless original&.id == row.id
      identity = identities.find(row.payload.fetch("target").fetch("user_app_id"))
      route = candidate(identity, proof.fetch("kind"), row, proof.fetch("grant"))
      raise Unavailable unless route && target(route) == row.payload["target"] && row.messages == [ message(route) ]
      route
    end

    # Release a held grant only together with a definitive unsent result.
    # Never follow a reused UserApp identifier to another account.
    def self.release!(row)
      target = row.payload.fetch("target")
      proof = target["staff_notice"]
      return unless proof.is_a?(Hash) && proof["kind"] == "once" && row.messages.one?
      user = User.lock.find_by(id: proof["user_id"], platform: "wechat", status: %w[active disabled])
      return unless user
      identity = UserApp.find_by(id: target["user_app_id"], appid: target["appid"], provider: "wechat", user: user)
      return unless identity
      ledger = Ledger.new(user, identity, row.messages.first.dig("content", "template_id"), "once")
      ledger.release!(proof["grant"], row)
    rescue Unavailable
      nil
    end

    private

    def node
      @node ||= Digest::SHA256.hexdigest([ "staff", @order.id, @user_id, @key, @event.details["attempt_no"],
        @event.details["version"] ].to_json)
    end

    def original
      Notification.where(subject: @order, event: @key).where("payload #>> '{target,staff_notice,node}' = ?", node).order(:id).first
    end

    def skipped?
      Log.exists?(category: "notification", action: "notification.staff_skipped", correlation_id: node)
    end

    def verify!
      raise Unavailable unless @event.status == "success" && Subscriptions.channel && @user_id.is_a?(Integer) &&
        @order.user_id != @user_id && @event.target_id == @order.id && !@order.supplement?
      @config = Settings.current(@key)
      raise Unavailable unless @config["enabled"] == true && @config["version"].present? &&
        Time.iso8601(@config.fetch("changed_at")) <= @event.created_at
      @due = @event.created_at
      if StaffChangeNotice::TIPS.key?(@key)
        raise Unavailable unless StaffChangeNotice.key(@order, @event, @user_id) == @key
      elsif @key == ContactChange::EVENT
        raise Unavailable unless @event.action == @key && InvitationNotice.contact_recipient(@order, @event) == @user_id
      else
        verify_invitation!
      end
      @user = User.lock("FOR UPDATE NOWAIT").find_by(id: @user_id, platform: "wechat", status: "active")
      raise Unavailable unless @user
    end

    def verify_invitation!
      round = @order.assignment
      facts = round.slice("attempt_no", "kind", "invited_at", "deadline", "accept_minutes")
      raise Unavailable unless @event.action == "appointment.invited" && Dispatch.settled?(@order) && @order.active_invitation?(round["attempt_no"]) &&
        @order.scheduled_at.future? && round["taker_user_id"] == @user_id && round["invited_taker_id"] == @order.taker_id &&
        @event.details == facts.merge("taker_id" => @order.taker_id, "order_no" => @order.order_no) &&
        Taker.live.exists?(id: @order.taker_id, user_id: @user_id, status: 1)
      return unless @key == InvitationNotice::REMINDER
      @due = InvitationNotice.reminder_at(@event, @order.invitation_due)
      raise Unavailable unless @due && @due <= Time.current
    end

    def identities
      UserApp.where(user_id: @user_id, provider: "wechat", status: "active", appid: App.wechat_mini_programs.select(:appid))
        .order(:id).includes(:app)
    end

    def choose
      accounts = identities.to_a
      Subscriptions::KINDS.each do |kind|
        accounts.each do |identity|
          route = candidate(identity, kind)
          return route if route
        end
      end
      nil
    end

    def candidate(identity, kind, row = nil, grant = nil)
      binding = @config.dig("templates", identity.appid, kind)
      return unless binding.is_a?(Hash) && binding["kind"] == kind && Subscriptions::KINDS.include?(kind) &&
        binding["mapping"].is_a?(Hash) && binding["revision"].present? && binding["template_id"].present? &&
        Time.iso8601(binding.fetch("bound_at")) <= @event.created_at && Subscriptions.eligible?(identity)
      ledger = Ledger.new(@user, identity, binding["template_id"], kind)
      period = Time.iso8601(binding.fetch("bound_at"))..@due
      if row
        return unless ledger.held?(grant, row, period)
      else
        grant = ledger.available(period)
        return unless grant
      end
      Route.new(identity, binding, ledger, grant)
    rescue Unavailable, TypeError, KeyError, ArgumentError
      nil
    end

    def target(route)
      identity, binding = route.identity, route.binding
      app = identity.app
      version = AppConfiguration.new(app).digest([ node, @event.id, @config, identity.id, identity.openid, identity.unionid,
        app.id, app.lock_version, app.app_authorization&.event_at, route.grant ])
      { "channel_type" => Subscriptions::CHANNEL, "channel_key" => "staff_#{app.id}", "app_id" => app.id, "appid" => app.appid,
        "user_app_id" => identity.id, "label" => "人员微信订阅", "staff_notice" => { "node" => node, "event_id" => @event.id,
          "user_id" => @user_id, "kind" => binding.fetch("kind"), "grant" => route.grant, "version" => version } }
    end

    def message(route)
      values = case @key
      when *StaffChangeNotice::TIPS.keys then { "tip" => StaffChangeNotice::TIPS.fetch(@key) }
      when ContactChange::EVENT then { "tip" => "联系方式或备注有更新，请回原单查看", "occurred_at" => @event.created_at }
      when InvitationNotice::REMINDER then { "tip" => "接单即将截止，请及时答复", "deadline" => @order.invitation_due }
      else { "tip" => "收到新的接单邀请，请及时答复", "deadline" => @order.invitation_due }
      end
      data = route.binding.fetch("mapping").to_h do |field, name|
        value = values.fetch(name)
        [ field, value.is_a?(String) ? value : value.iso8601 ]
      end
      { "id" => "staff", "type" => "staff_template", "content" => { "template_id" => route.binding.fetch("template_id"), "data" => data } }
    end
  end
end
