# frozen_string_literal: true

require "json"
require "uri"

module StarterCapistrano
  # Verifies post-restart /up and /up/deploy responses against the deployed Medical Companion release and fresh Sidekiq process.
  class DeployVerifier
    APP_NAME = "medical-companion"
    DEFAULT_REQUIRED_QUEUES = %w[default].freeze
    CLOCK_SKEW_SECONDS = 2.0
    MAX_BEAT_AGE_SECONDS = 20.0

    Result = Data.define(:ok, :reason, :summary) do
      def ok? = ok
    end

    def self.deploy_check_url(health_check_url)
      uri = URI.parse(health_check_url.to_s)
      uri.path = "/up/deploy"
      uri.query = nil
      uri.fragment = nil
      uri.to_s
    end

    def self.parse_curl_output(raw)
      text = raw.to_s
      return [ "", "" ] if text.empty?

      trimmed = text.sub(/\r?\n\z/, "")
      if (newline_idx = trimmed.rindex("\n"))
        [ trimmed[0...newline_idx], trimmed[(newline_idx + 1)..].to_s.strip ]
      elsif trimmed.match?(/\A\d{3}\z/)
        [ "", trimmed ]
      else
        [ trimmed, "" ]
      end
    end

    def self.verify(
      up_http_code:,
      deploy_http_code:,
      deploy_body:,
      expected_release:,
      expected_revision: nil,
      expected_jobs_pid: nil,
      jobs_service_active: true,
      restarted_at: nil,
      checked_at: nil,
      max_beat_age: MAX_BEAT_AGE_SECONDS,
      required_queues: DEFAULT_REQUIRED_QUEUES
    )
      up_code = up_http_code.to_s.strip
      unless up_code == "200"
        return fail_result("/up 返回 #{code_label(up_code)}，预期 200")
      end

      deploy_code = deploy_http_code.to_s.strip
      unless deploy_code == "200"
        return fail_result("/up/deploy 返回 #{code_label(deploy_code)}，无法确认新发布的 Medical Companion 进程与数据库连接")
      end

      payload = parse_json_hash(deploy_body)
      return fail_result("/up/deploy 响应不是有效的 JSON 对象") unless payload

      if payload["app"].to_s != APP_NAME
        return fail_result("/up/deploy 所属应用为 #{payload['app'].inspect}，预期 #{APP_NAME}")
      end

      if payload["release"].to_s != expected_release.to_s
        return fail_result("Web 进程仍运行版本 #{payload['release'].inspect}，预期 #{expected_release}")
      end

      expected_rev = expected_revision.to_s.strip
      if !expected_rev.empty? && payload["revision"].to_s != expected_rev
        return fail_result("Web 进程代码版本为 #{payload['revision'].inspect}，预期 #{expected_rev}")
      end

      unless payload["database"] == "ok"
        return fail_result("数据库读取检查失败（database=#{payload['database'].inspect}）")
      end

      unless payload.dig("sidekiq", "ok") == true
        return fail_result("Sidekiq 任务队列状态读取失败")
      end

      unless jobs_service_active
        return fail_result("任务服务当前未处于 active 状态，Sidekiq 进程可能已退出")
      end

      expected_pid = nil
      unless expected_jobs_pid.nil?
        expected_pid = expected_jobs_pid.to_i
        unless expected_pid.positive?
          return fail_result("任务服务当前无运行中的主进程（MainPID=#{expected_pid}），Sidekiq 进程可能已退出")
        end
      end

      reference_time = (checked_at || payload["checked_at"]).to_f
      unless reference_time.positive?
        return fail_result("/up/deploy 缺少有效的检查时间（checked_at），无法确认 Sidekiq 心跳是否新鲜")
      end

      verify_sidekiq_process(
        processes: Array(payload.dig("sidekiq", "processes")),
        expected_release:,
        expected_pid:,
        restarted_at:,
        reference_time:,
        max_beat_age:,
        required_queues:
      )
    end

    class << self
      private

      def verify_sidekiq_process(processes:, expected_release:, expected_pid:, restarted_at:, reference_time:, max_beat_age:, required_queues:)
        expected_tag = "#{APP_NAME}:#{expected_release}"
        required = Array(required_queues).map(&:to_s)

        matched = processes.find do |proc|
          fresh_matching_worker?(
            proc:,
            expected_tag:,
            expected_pid:,
            restarted_at:,
            reference_time:,
            max_beat_age:,
            required_queues: required
          )
        end

        if matched
          return Result.new(
            ok: true,
            reason: nil,
            summary: "app=#{APP_NAME} release=#{expected_release} db=ok sidekiq_pid=#{matched['pid']}"
          )
        end

        if processes.empty?
          return fail_result("Medical Companion Sidekiq（#{expected_tag}）尚未向任务队列注册心跳")
        end

        seen = processes.map do |proc|
          next proc.inspect unless proc.is_a?(Hash)

          "pid=#{proc['pid']},tag=#{proc['tag']},stopping=#{proc['stopping']},started_at=#{proc['started_at']},beat=#{proc['beat']},queues=#{Array(proc['queues']).join(',')}"
        end.join("; ")

        fail_result(
          "未检测到本次新启动的 Medical Companion Sidekiq 心跳（预期 tag=#{expected_tag}" \
          "#{expected_pid ? ", pid=#{expected_pid}" : ''}；当前队列进程：#{seen}）"
        )
      end

      def fresh_matching_worker?(proc:, expected_tag:, expected_pid:, restarted_at:, reference_time:, max_beat_age:, required_queues:)
        return false unless proc.is_a?(Hash)
        return false unless proc["tag"].to_s == expected_tag
        return false unless proc["stopping"] == false
        return false if expected_pid && proc["pid"].to_i != expected_pid

        started_at = proc["started_at"].to_f
        beat = proc["beat"].to_f
        return false unless beat.positive? && beat >= started_at - 1.0

        if restarted_at
          restart_ts = restarted_at.to_f
          return false if started_at < restart_ts - CLOCK_SKEW_SECONDS
          return false if beat < restart_ts
        end

        return false if reference_time - beat > max_beat_age.to_f

        (required_queues - Array(proc["queues"]).map(&:to_s)).empty?
      end

      def parse_json_hash(raw)
        parsed = JSON.parse(raw.to_s)
        parsed.is_a?(Hash) ? parsed : nil
      rescue JSON::ParserError
        nil
      end

      def code_label(code)
        code.empty? ? "no response" : code
      end

      def fail_result(reason)
        Result.new(ok: false, reason:, summary: nil)
      end
    end
  end
end
