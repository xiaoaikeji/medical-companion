module Notifications
  module StaffSubscriptions
    # Bind only a template confirmed for this exact app. Operational changes
    # keep unrelated settings intact. No default publication or retry policy.
    class Settings
      def self.current(event, record = Setting.find_by(key: "notifications"))
        raise Unavailable unless EVENTS.include?(event)
        value = record ? record.settings.fetch("events", {}) : {}
        raise Unavailable unless value.is_a?(Hash)
        config = value.fetch(event, {})
        raise Unavailable unless config.is_a?(Hash) && config.fetch("templates", {}).is_a?(Hash)
        config
      end

      def self.revision(event, record = Setting.find_by(key: "notifications"))
        Digest::SHA256.hexdigest([ event, current(event, record) ].to_json)
      end

      def self.bind!(app:, event:, kind:, template_id:, mapping:, revision:, actor:)
        raise Unavailable unless Appointments::NoticeAccount.manager?(actor) && app&.code_capable? &&
          Appointments::NoticeAccount.verified?(app) && EVENTS.include?(event) && KINDS.include?(kind) &&
          template_id.is_a?(String) && template_id.present? && mapping.is_a?(Hash)
        version = app.lock_version
        remote = StaffSubscriptions.channel&.template(app, template_id)
        binding = { "template_id" => template_id, "mapping" => mapping.stringify_keys, "kind" => kind }
        raise Unavailable unless valid_template?(event, app, binding, remote)
        binding.merge!("revision" => remote.revision, "bound_at" => Time.current.iso8601(6))

        save!(event, revision, actor, "notification.template_bind", app) do |config|
          raise Unavailable unless app.lock_version == version && Appointments::NoticeAccount.verified?(app)
          config["templates"] ||= {}
          config["templates"][app.appid] ||= {}
          raise Unavailable unless config["templates"][app.appid].is_a?(Hash)
          config["templates"][app.appid][kind] = binding
        end
      end

      def self.switch!(event:, enabled:, revision:, actor:, lead_minutes: nil)
        raise Unavailable unless [ true, false ].include?(enabled) && (!enabled || StaffSubscriptions.channel)
        reminder = event == "appointment.invitation_reminder"
        if enabled && reminder
          raise Unavailable unless lead_minutes.is_a?(Integer) && lead_minutes.positive? && lead_minutes < Directory.accept_minutes
        elsif lead_minutes
          raise Unavailable
        end
        save!(event, revision, actor, "notification.staff_switch") do |config|
          raise Unavailable if enabled && config["templates"].blank?
          config["enabled"] = enabled
          config["lead_minutes"] = lead_minutes if reminder && enabled
          config["changed_at"] = Time.current.iso8601(6)
        end
      end

      def self.authorized?(app, grant)
        EVENTS.any? do |event|
          binding = current(event).dig("templates", app.appid, grant.kind)
          binding.is_a?(Hash) && binding["template_id"] == grant.template_id && Time.iso8601(binding.fetch("bound_at")) <= grant.time
        rescue Unavailable, ArgumentError, KeyError, TypeError
          false
        end
      end

      def self.valid_template?(event, app, binding, remote)
        return false unless remote.is_a?(Template) && remote.app_id == app.id && remote.id == binding["template_id"] &&
          remote.kind == binding["kind"] && remote.revision.is_a?(String) && remote.revision.present? &&
          remote.fields.is_a?(Array) && remote.fields.all?(String) && remote.fields.sort == binding.fetch("mapping").keys.sort
        mapping = binding.fetch("mapping")
        if Appointments::StaffChangeNotice::TIPS.key?(event)
          # Former workers receive only a generic release, without a link,
          # date, new assignee or any original order data.
          return mapping.size == 1 && mapping.keys.first.match?(/\Athing[1-9]\d*\z/) && mapping.values == [ "tip" ]
        end
        contact = event == "appointment.contact_changed"
        return false unless mapping.value?("tip") && (contact || mapping.value?("deadline"))
        mapping.all? do |field, value|
          case field
          when /\Athing[1-9]\d*\z/ then value == "tip"
          when /\Atime[1-9]\d*\z/ then value == (contact ? "occurred_at" : "deadline")
          else false
          end
        end
      end

      def self.save!(event, revision, actor, action, app = nil)
        Setting.transaction do
          raise Unavailable unless Appointments::NoticeAccount.manager?(actor)
          app&.lock!
          Setting.insert_all([ { key: "notifications" } ], unique_by: :key)
          record = Setting.lock.find_by!(key: "notifications")
          raise Unavailable unless self.revision(event, record) == revision
          data = record.settings.deep_dup
          data["events"] ||= {}
          config = current(event, record).deep_dup
          yield config
          config["version"] = SecureRandom.uuid
          data["events"][event] = config
          record.update!(settings: data)
          Log.record!(category: "notification", action: action, actor: actor, target: app || record,
            details: { event: event, enabled: config["enabled"] == true, revision: config["version"] })
          self.revision(event, record.reload)
        end
      end
      private_class_method :save!
    end
  end
end
