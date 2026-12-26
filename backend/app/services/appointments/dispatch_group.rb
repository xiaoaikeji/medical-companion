module Appointments
  # Only a system administrator can confirm that the existing robot serves
  # all sources. The template's own switch and enable audit are the grant.
  class DispatchGroup
    EVENT = "appointment.timed_out"
    Channel = Notifications::Channels::WecomGroup
    class Invalid < Notifications::Error; end

    def initialize
      @active = GroupNoticeTemplate.find_by(event: EVENT, enabled: true)
    end

    attr_reader :active

    def channel
      key = Notifications::GroupNotice.configured_key
      return unless key
      @channel ||= Channel.validate_key!(key) || Channel.credential_id(key)
    rescue Notifications::Error
      nil
    end

    # A confirmed rotation keeps the stable target. Changing/clearing the
    # default group, even temporarily, invalidates the old confirmation.
    def route
      return unless channel
      @route ||= begin
        switch = Log.where(category: "wechat", action: "wechat.notification_settings", source: "admin",
          target_type: "Setting", status: "success").where("details->'fields' @> '[\"webhook_key\"]'::jsonb")
          .where.not("details->'fields' @> '[\"same_robot\"]'::jsonb").maximum(:id)
        Digest::SHA256.hexdigest([ channel, switch ].to_json)
      end
    end

    def grant(actor)
      scope = Setting.find_by(key: "admin_user_access:#{actor.id}")
      [ actor.session_version, scope&.id, scope&.updated_at&.iso8601(6) ]
    end

    def confirmation(template, actor)
      facts = [ actor.id, grant(actor), route, active&.id, active&.generation, active&.updated_at&.iso8601(6), template.id, template.revision,
        template.updated_at.iso8601(6), template.enabled?, template.generation ]
      OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, facts.to_json)
    end

    def self.change!(template, value, actor, signature)
      GroupNoticeTemplate.transaction do
        raise Invalid, "请重新核对系统管理权限" unless NoticeAccount.manager?(actor)
        # Same lock order as WecomSettings.save and WecomGroup.rotate!.
        GroupNoticeTemplate.connection.execute("SELECT pg_advisory_xact_lock(71020012)")
        GroupNoticeTemplate.connection.execute("SELECT pg_advisory_xact_lock(71020013)")
        template.lock!
        actor.reload
        group = new
        if value
          raise Invalid, "请先配置企业微信群机器人" unless group.channel
          DispatchGroupNotice.validate!(template.messages)
        end
        unless signature.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(signature, group.confirmation(template, actor)) &&
            template.enabled? != value
          raise Invalid, "通知群或模板已变化，请刷新后重新确认"
        end
        template.change_enabled!(value) do
          yield(value ? { scope: "global", route: group.route, grant: group.grant(actor), generation: template.generation } : {})
        end
      end
    end

    def approval
      return unless active && route
      entry = Log.where(category: "notification", action: "notification.group_enable", status: "success", source: "admin",
        target_type: "GroupNoticeTemplate", target_id: active.id, actor_type: "Admin").order(id: :desc).first
      return unless entry && entry.details["scope"] == "global" && entry.details["route"] == route && entry.details["generation"] == active.generation
      actor = Admin.find_by(id: entry.actor_id)
      entry if actor && Admins::UserAccess.new(actor).global_admin? && entry.details["grant"] == grant(actor)
    end
  end
end
