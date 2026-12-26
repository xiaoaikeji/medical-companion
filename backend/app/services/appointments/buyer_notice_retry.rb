module Appointments
  # The original buyer node has exactly one official-account template. Never
  # infer a retry from error text, a top-level failure or a historical receipt.
  class BuyerNoticeRetry
    class Changed < Notifications::Error; end
    class ResendDenied < StandardError
      def initialize(reason = "无法核实本次补发权限，未发送") = super(reason)
    end
    PAUSED = "重试设置已变更，暂停自动重试"
    LABELS = { "retryable" => "等待自动重试", "exhausted" => "已达重试上限", "paused" => PAUSED,
      "rejected" => "发送失败，不自动重试", "unknown" => "结果待核实", "accepted" => "渠道已接受", "skipped" => "提醒已失效" }.freeze

    # Manual authorization is required even when automatic retries were never configured.
    def self.buyer?(row)
      row.subject_type == "Order" && BuyerNotice::EVENTS.key?(row.event) &&
        row.payload.dig("target", "channel_type") == "wechat_official_account" &&
        (row.payload.dig("target", "order_notice").present? || row.messages.any? { |message| message["type"] == "template" })
    end

    def self.for(row)
      return unless buyer?(row)
      target = row.payload["target"]
      return unless target["order_notice"].is_a?(Hash)
      schedule = target["order_notice"]["retry"]
      return unless schedule.is_a?(Hash) && Directory::BuyerNoticeRules.valid?(Directory::BuyerNoticeRules::RETRY, schedule["minutes"])
      return unless row.messages.one? && row.messages.first.values_at("type", "id") == %w[template template]
      return unless row.results.empty? || (row.results.one? && row.results.first["message_id"] == "template")

      new(row, schedule)
    end

    def self.scheduled
      Notification.where(subject_type: "Order", event: BuyerNotice::EVENTS.keys, status: "failed", scheduled_at: ..Time.current)
        .where("response_data #>> '{messages,0,buyer_state}' = 'retryable'")
    end

    def initialize(row, schedule)
      @row, @schedule = row, schedule
    end

    def due?
      last = @row.result_for("template")
      @row.status == "failed" && @row.scheduled_at && last["status"] == "failed" && last["buyer_state"] == "retryable" &&
        evidence?(last) && last["automatic_count"].is_a?(Integer) && last["automatic_count"].between?(0, limit - 1) &&
        last["retry_at"].is_a?(String) && Time.iso8601(last["retry_at"]) <= Time.current
    rescue ArgumentError
      false
    end

    def exhausted?(item)
      item["status"] == "failed" && item["buyer_state"] == "exhausted" &&
        item["automatic_count"].eql?(limit) && evidence?(item)
    end

    def check!
      raise Changed, PAUSED unless @schedule == Directory::BuyerNoticeRules.retry_schedule
    end

    def self.pending(last, mode)
      last.slice("automatic_count").merge("message_id" => "template", "status" => "pending", "attempt_kind" => mode,
        "attempt_count" => last.fetch("attempt_count"),
        "history" => last.fetch("history", []) + [ last.except("history", "message_id") ])
    end

    def record(result)
      result["attempt_kind"] ||= "initial"
      result["automatic_count"] ||= 0
      if result["stage"] == "request_started"
        result["automatic_count"] += 1 if result["attempt_kind"] == "automatic"
        return result
      end

      result["buyer_state"] = case result["stage"]
      when "channel_accepted" then "accepted"
      when "awaiting_verification" then "unknown"
      when "disabled" then "skipped"
      when "retry_paused" then "paused"
      else classify(result)
      end
      result
    end

    def scheduled_at
      result = @row.result_for("template")
      Time.iso8601(result.fetch("retry_at")) if result["buyer_state"] == "retryable"
    end

    def self.check_manual!(row, actor, attempt)
      raise Notifications::Error, "无权补发此提醒" unless NoticeAccount.manager?(actor)
      unless row.status == "failed" && row.attempt_count.to_s == attempt.to_s &&
          row.payload.dig("target", "order_notice").is_a?(Hash) && row.messages.one? &&
          row.messages.first.values_at("type", "id") == %w[template template] && row.results.one? &&
          failed_receipt?(row.result_for("template"))
        raise Notifications::Error, "提醒结果已变化，请刷新后核对"
      end
      BuyerNotice.check!(row) if row.event == BookingReminder::EVENT
    end

    # The same notification lock spans this check and the send. A legacy
    # manual queue with no evidence of which attempt was authorized stops here.
    def self.check_sender!(row)
      item = row.result_for("template")
      return unless item["attempt_kind"] == "manual" || (item["attempt_kind"].nil? && item["history"].present?)
      unless item["history"].is_a?(Array) && failed_receipt?(item["history"].last)
        raise BuyerNotice::Skip, "原补发依据无法核实"
      end

      Admin.uncached do
        entry = Log.where(target_type: "Notification", target_id: row.id, category: "notification", source: "admin",
          action: "notification.retry", status: "success", actor_type: "Admin").order(id: :desc).first
        unless entry && entry.details["message_ids"] == [ "template" ] && entry.details["notice_attempt"] == row.attempt_count - 1
          raise ResendDenied
        end
        actor = Admin.find_by(id: entry.actor_id)
        raise ResendDenied unless actor && Admins::UserAccess.new(actor).global_admin?
      end
    end

    # An authorization denial before posting is not a new provider result.
    # Keep the failed item, including its retry deadline and automatic count.
    def self.restore_failed!(row, reason)
      history = row.result_for("template").fetch("history")
      original = history.last.merge("message_id" => "template")
      original["history"] = history[0...-1] if history.size > 1
      row.response_data = row.response_data.merge("messages" => [ original ])
      Log.record!(source: "job", category: "notification", action: "notification.retry", target: row,
        status: "failed", details: { reason: reason })
    end

    def self.failed_receipt?(item)
      return false unless item.is_a?(Hash) && item["status"] == "failed" && item["attempt_count"].is_a?(Integer) && item["provider_state"].nil?
      return true if item["stage"].in?(%w[validation_failed retry_paused])
      return false unless item["stage"] == "channel_rejected" && item["response"].is_a?(Hash)

      code = item["response"]["errcode"]
      code.is_a?(Integer) && ![ -1, 0 ].include?(code)
    end
    private_class_method :failed_receipt?

    private

    def limit = @schedule.fetch("minutes").size

    def evidence?(result)
      case result["evidence"]
      when "preflight" then result["stage"] == "validation_failed"
      when "token_rejected"
        result["stage"] == "channel_rejected" && [ 40014, 42001 ].include?(result.dig("response", "errcode"))
      else false
      end
    end

    def classify(result)
      return "rejected" unless result["status"] == "failed" && evidence?(result)
      return "paused" unless @schedule == Directory::BuyerNoticeRules.retry_schedule

      used = result.fetch("automatic_count")
      return "exhausted" if used >= limit

      result["retry_at"] = (Time.current + @schedule["minutes"].fetch(used).minutes).iso8601(6)
      "retryable"
    end
  end
end
