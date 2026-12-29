module Notifications
  class Delivery
    def self.run(id, job_id: nil)
      Notification.connection_pool.with_connection do |db|
        lock = "hashtextextended('peizhen.notification:#{Integer(id)}', 0)"
        return unless db.select_value("SELECT pg_try_advisory_lock(#{lock})")
        begin
          new(Notification.find(id), job_id).run
        ensure
          db.execute("SELECT pg_advisory_unlock(#{lock})")
        end
      end
    end

    def initialize(row, job_id)
      @row, @job_id = row, job_id
    end

    def run
      return if @row.scheduled_at&.future?
      interrupted = @row.status == "sending" && !@row.response_data.key?("finished_at")
      @buyer_retry = Appointments::BuyerNoticeRetry.for(@row)
      automatic = @buyer_retry&.due?
      return unless @row.status == "pending" || interrupted || automatic
      predecessor = @row.payload.dig("target", "after_notification_id")
      if predecessor && Notification.where(id: predecessor, status: %w[pending sending])
          .where("response_data ->> 'finished_at' IS NULL").exists?
        return
      end

      subject = @row.subject
      data = @row.response_data.except("finished_at")
      if automatic
        prior = @row.result_for("template")
        data["messages"] = [ Appointments::BuyerNoticeRetry.pending(prior, "automatic") ]
      end
      @row.update!(status: "sending", attempt_count: @row.attempt_count + 1, last_attempt_at: Time.current,
        job_id: @job_id, response_data: data)
      generation = @row.payload.fetch("target").fetch("generation", 0)
      @row.messages.each do |message|
        result = @row.result_for(message["id"])
        if result["status"] == "sending" && result["stage"] == "request_started"
          save_result(message, result.merge("stage" => "awaiting_verification", "provider_state" => "unknown",
            "error_message" => "发送进程中断，请到渠道核实该条消息"))
        end
        next unless result["status"] == "pending"
        if subject.respond_to?(:notification_deliverable?) && !subject.notification_deliverable?(@row.event, generation: generation)
          save_result(message, result.merge("status" => "failed", "stage" => "disabled", "error_message" => "此事件通知已关闭"))
          next
        end
        if (StaffSubscriptions::EVENTS.include?(@row.event) || @row.payload.dig("target", "staff_notice")) &&
            @row.payload.dig("target", "channel_type") != StaffSubscriptions::CHANNEL
          save_result(message, result.merge("status" => "failed", "stage" => "disabled", "error_message" => "人员提醒渠道不符"))
          next
        end
        # A buyer event cannot become a generic text, group or customer
        # service message by dropping the original template and its proof.
        if @row.payload.dig("target", "order_notice") || Appointments::BuyerNotice::EVENTS.key?(@row.event)
          begin
            Appointments::BuyerNotice.check!(@row)
            Appointments::BuyerNoticeRetry.check_sender!(@row)
            @buyer_retry.check! if @buyer_retry && result["attempt_kind"] == "automatic"
          rescue Appointments::BuyerNoticeRetry::Changed => error
            save_result(message, result.merge("status" => "failed", "stage" => "retry_paused", "error_message" => error.message))
            next
          rescue Appointments::BuyerNotice::Skip => error
            save_result(message, result.merge("status" => "failed", "stage" => "disabled", "error_message" => error.message))
            next
          end
        end
        # 在外部调用前单独提交。进程中断留下 sending，永不当成未发送重试。
        save_result(message, result.merge("status" => "sending", "attempt_count" => result["attempt_count"].to_i + 1,
          "last_attempt_at" => Time.current.iso8601, "stage" => "request_started", "response" => nil, "error_message" => nil, "provider_state" => nil, "sent_at" => nil))
        begin
          Appointments::DispatchGroupNotice.check!(@row) if @row.event == Appointments::DispatchGroup::EVENT
          outcome = channel.send_message(message, notification: @row)
          raise HttpConnection::Unavailable unless outcome["status"].in?(%w[sent failed])
          accepted = outcome["status"] == "sent"
          save_result(message, @row.result_for(message["id"]).merge("status" => accepted ? "sent" : "failed",
            "stage" => accepted ? "channel_accepted" : "channel_rejected", "response" => outcome["response"],
            "error_message" => outcome["error_message"],
            "sent_at" => accepted ? Time.current.iso8601 : nil).merge(outcome.slice("evidence")))
        rescue Appointments::BuyerNoticeRetry::Changed => error
          save_result(message, @row.result_for(message["id"]).merge("status" => "failed", "stage" => "retry_paused", "error_message" => error.message))
        rescue HttpConnection::Unavailable
          save_result(message, @row.result_for(message["id"]).merge("provider_state" => "unknown", "stage" => "awaiting_verification",
            "error_message" => "请求结果待核实，请先核对渠道，系统不会自动补发"))
        rescue Appointments::BuyerNotice::Skip, Appointments::DispatchGroupNotice::Skip, StaffSubscriptions::Unavailable => error
          save_result(message, @row.result_for(message["id"]).merge("status" => "failed", "stage" => "disabled", "error_message" => error.message))
        rescue Error => error
          failure = @row.result_for(message["id"]).merge("status" => "failed", "stage" => "validation_failed", "error_message" => error.message)
          failure["evidence"] = "preflight" if @buyer_retry && error.is_a?(Appointments::BuyerNotice::PreflightUnavailable)
          save_result(message, failure)
        end
      end
      finish
    rescue Appointments::BuyerNoticeRetry::ResendDenied => error
      @row.transaction do
        Appointments::BuyerNoticeRetry.restore_failed!(@row, error.message)
        finish
      end
    end

    private

    def channel
      @channel ||= case @row.payload.dig("target", "channel_type")
      when StaffSubscriptions::CHANNEL then Channels::StaffSubscription.new
      when "wecom_group" then Channels::WecomGroup.new(@row.payload["target"])
      when "wechat_official_account" then Channels::OfficialAccount.new(@row.payload["target"])
      else raise Error, "不支持的通知渠道"
      end
    end

    def save_result(message, result)
      @buyer_retry&.record(result)
      rows = @row.results.reject { |r| r["message_id"] == message["id"] }
      rows << result.merge("message_id" => message["id"])
      @row.transaction do
        @row.update!(response_data: @row.response_data.merge("messages" => rows))
        if @row.payload.dig("target", "channel_type") == StaffSubscriptions::CHANNEL &&
            (result["stage"] == "disabled" || result["evidence"] == "unused")
          Appointments::StaffNotice.release!(@row)
        end
      end
    end

    def finish
      all_sent = @row.messages.all? { |m| @row.result_for(m["id"])["status"] == "sent" }
      status = if all_sent
        "sent"
      elsif @row.uncertain?
        "sending"
      elsif @row.results.any? { |r| r["status"] == "failed" }
        "failed"
      else
        "sending"
      end
      errors = @row.results.filter_map do |result|
        error = @row.delivery_error(result)
        "#{result['message_id']}：#{error}" if error.present?
      end
      @row.transaction do
        @row.scheduled_at = @buyer_retry.scheduled_at if @buyer_retry
        @row.update!(status: status, sent_at: all_sent ? Time.current : nil, error_message: errors.join("；").presence,
          response_data: @row.response_data.merge("finished_at" => Time.current.iso8601))
        subject = @row.subject
        subject.notification_delivery_finished!(@row) if subject.respond_to?(:notification_delivery_finished!)
      end
    end
  end
end
