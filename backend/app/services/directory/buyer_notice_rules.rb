module Directory
  # Configuration only. Delivery proofs include the whole events[event] hash,
  # so importance must not alter it or the switch's own change history.
  class BuyerNoticeRules
    EVENTS = Appointments::BuyerNotice::LABELS.keys.to_h { |event| [ event.sub("appointment.", "notice_important_"), event ] }.freeze
    RETRY = "notice_retry_minutes"
    FIELDS = EVENTS.merge(RETRY => "retry_minutes").freeze
    LABELS = EVENTS.transform_values { |event| "下单人公众号提醒重要性 · #{Appointments::BuyerNotice::LABELS.fetch(event)}" }
      .merge(RETRY => "下单人公众号提醒重试间隔").freeze
    Rule = Data.define(:value, :status, :version, :effective_at, :token) do
      def published? = status == :published
      def retry_limit = (value.size if value.is_a?(Array))
    end

    def self.read(actor:)
      raise Change::Denied unless actor.is_a?(Admin) && actor.persisted?

      Setting.uncached do
        admin = Admin.find_by(id: actor.id)
        access = Admins::UserAccess.new(admin) if admin
        raise Change::Denied unless admin && PeizhenCatalog.allowed?(admin, access)

        editable = Change.manage?(access, admin)
        record = Setting.find_or_initialize_by(key: "notifications")
        logs = Log.directory_changes.where(target_type: "Setting", target_id: record.id, action: FIELDS.keys.map { |key| "directory.#{key}" })
          .select("DISTINCT ON (action) *").order(:action, id: :desc).index_by(&:action) if record.persisted?
        FIELDS.to_h do |kind, field|
          log = logs&.fetch("directory.#{kind}", nil)
          [ field, read_rule(kind, record, log, (admin if editable)) ]
        end
      end
    end

    # A worker needs only the currently published retry rule, never an
    # administrator's edit credentials or an inferred default.
    def self.retry_schedule
      Setting.uncached do
        record = Setting.find_by(key: "notifications")
        next unless record

        log = Change.history(RETRY, record).order(id: :desc).first
        rule = read_rule(RETRY, record, log, nil)
        { "publication" => log.id, "minutes" => rule.value } if rule.published?
      end
    end

    # Importance belongs to the new message, independent of its retry schedule.
    def self.importance(event)
      kind = EVENTS.key(event)
      return unless kind
      Setting.uncached do
        record = Setting.find_by(key: "notifications")
        next unless record

        log = Change.history(kind, record).order(id: :desc).first
        rule = read_rule(kind, record, log, nil)
        { "publication" => log.id, "important" => rule.value } if rule.published?
      end
    end

    # Submit only explicitly edited fields, keyed by the exact event or retry_minutes.
    def self.publish!(actor:, edits:)
      raise Change::Denied unless actor.is_a?(Admin) && actor.persisted?
      raise Change::Conflict, "请核对要修改的提醒规则" unless edits.is_a?(Hash) && edits.any?
      changes = edits.to_h do |field, edit|
        kind = FIELDS.key(field)
        unless kind && edit.is_a?(Hash) && edit.size == 2 && edit.key?(:value) && edit[:token].is_a?(String)
          raise Change::Conflict, "请核对要修改的提醒规则"
        end
        [ kind, { value: edit[:value], revision: edit[:token] } ]
      end
      Change.new(actor: actor, revision: nil).settings(changes)
    end

    def self.revision(kind, actor, token)
      return unless token.is_a?(String)

      verifier.verified(token, purpose: purpose(kind, actor))
    end

    def self.valid?(kind, value)
      return value.is_a?(Array) && value.all? { |n| n.is_a?(Integer) && n.positive? } if kind == RETRY

      EVENTS.key?(kind) && (value == true || value == false)
    end

    def self.stored(kind, record)
      values = kind == RETRY ? record.settings : record.settings.fetch("buyer_importance", {})
      field = FIELDS.fetch(kind)
      return values[field] if values.is_a?(Hash) && (!values.key?(field) || valid?(kind, values[field]))

      raise Change::Conflict, "原提醒规则异常，请先核对"
    end

    def self.published?(kind, value, log)
      return false unless log&.actor_id && valid?(kind, value)

      details = log.details
      details.is_a?(Hash) && details["version"].is_a?(Integer) && details["version"].positive? &&
        details["after"].eql?({ kind => value }) && details["effective_at"].is_a?(String) &&
        Time.iso8601(details["effective_at"]) <= Time.current
    rescue ArgumentError
      false
    end

    def self.describe(kind, value)
      return "未设置" if value.nil?
      return unless valid?(kind, value)
      return value ? "重要" : "普通" unless kind == RETRY
      return "不重试" if value.empty?

      intervals = value.map { |n| "#{n} 分钟" }.join("、")
      "最多重试 #{value.size} 次，依次间隔 #{intervals}"
    end

    def self.read_rule(kind, record, log, admin)
      value = stored(kind, record)
      if admin
        revision = Change.revision(kind, record, nil, latest: { record.id => log&.id })
        token = verifier.generate(revision, purpose: purpose(kind, admin))
      end
      if published?(kind, value, log)
        Rule.new(value.freeze, :published, log.details["version"], log.details["effective_at"], token)
      else
        Rule.new(nil, value.nil? ? :unset : :unpublished, nil, nil, token)
      end
    rescue Change::Conflict
      Rule.new(nil, :invalid, nil, nil, nil)
    end

    def self.verifier = Rails.application.message_verifier("peizhen_booking_settings")
    def self.purpose(kind, actor) = "buyer-notice-rule:#{actor.id}:#{kind}"
    private_class_method :read_rule, :verifier, :purpose
  end
end
