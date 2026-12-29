module Notifications
  module Channels
    class StaffSubscription
      def send_message(message, notification:)
        channel = StaffSubscriptions.channel
        raise StaffSubscriptions::Unavailable unless channel
        route = Appointments::StaffNotice.route!(notification)
        app = route.identity.app
        binding = route.binding
        template = preflight(channel, app, binding.fetch("template_id"))
        raise StaffSubscriptions::Unavailable unless StaffSubscriptions::Settings.valid_template?(notification.event, app, binding, template) &&
          binding["revision"] == template.revision
        # Remote preflight may have overlapped reassignment or revocation.
        current = Appointments::StaffNotice.route!(notification)
        result = submit(channel, current, message)
        case result
        when :accepted then { "status" => "sent" }
        when :rejected, :unused
          { "status" => "failed", "error_message" => "微信未接受人员提醒", "evidence" => result.to_s }
        else raise HttpConnection::Unavailable
        end
      end

      private

      def preflight(channel, app, template_id)
        channel.template(app, template_id)
      rescue Wechat::BaseClient::Rejected, Wechat::Error, HttpConnection::Unavailable
        # No delivery request has started, so this hold can be released.
        raise StaffSubscriptions::Unavailable
      end

      def submit(channel, route, message)
        channel.deliver(route.identity, message.fetch("content"))
      rescue StandardError
        # Once the request has started, never infer non-consumption.
        raise HttpConnection::Unavailable, cause: nil
      end
    end
  end
end
