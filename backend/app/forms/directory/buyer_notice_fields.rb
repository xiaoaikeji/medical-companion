module Directory
  # The shared reminder form saves only edited values. Bind each displayed
  # choice to its publication token so another operator's edits survive.
  class BuyerNoticeFields
    STATUS = { unset: "未设置", unpublished: "原值未发布", invalid: "原值待核实" }.freeze
    IMPORTANCE = { "important" => "重要", "ordinary" => "普通" }.freeze

    def initialize(actor, values: nil, tokens: nil)
      @actor = actor
      @rules = BuyerNoticeRules.read(actor: actor)
      @settings = Setting.find_or_initialize_by(key: "notifications")
      @versions = Change.history_versions(@settings, Change::NOTICE_EVENTS.keys)
      @values, @tokens = values, tokens
    end

    def rule(kind) = @rules.fetch(BuyerNoticeRules::FIELDS.fetch(kind))
    def status(kind) = STATUS[rule(kind).status]
    def enabled?(key) = Change.values(key, @settings).fetch(key)

    def inline(kind)
      key = Change::NOTICE_EVENTS.key?(kind)
      selected = original(kind)
      { field: kind, value: (!key && rule(kind).status == :unset ? "ordinary" : selected),
        token: (token(kind) if key || rule(kind).token), status: (status(kind) unless key) }
    end

    def value(kind)
      text = @values[kind] if @values.is_a?(ActionController::Parameters)
      text.is_a?(String) ? text : original(kind)
    end

    def token(kind)
      return @tokens[kind] if @tokens.is_a?(ActionController::Parameters)
      revision = if Change::NOTICE_EVENTS.key?(kind)
        Change.revision(kind, @settings, nil, latest: { @settings.id => @versions["directory.#{kind}"] })
      else
        rule(kind).token
      end
      verifier.generate([ original(kind), revision ], purpose: purpose(kind))
    end

    def edits!
      unless @values.is_a?(ActionController::Parameters) && @values.present? && @tokens.is_a?(ActionController::Parameters) &&
          (@values.keys - Change::NOTICE_EVENTS.keys - BuyerNoticeRules::FIELDS.keys).empty?
        raise Change::Conflict, "请核对提醒开关、重要性和重试间隔"
      end

      @values.each_pair.with_object({}) do |(kind, text), edits|
        signature = @tokens[kind]
        pair = verifier.verified(signature, purpose: purpose(kind)) if signature.is_a?(String)
        unless text.is_a?(String) && pair && pair.last.is_a?(String)
          raise Change::Conflict, "提醒设置已失效，请刷新后重新核对"
        end
        next if text == pair.first
        edits[kind] = { value: parse(kind, text), revision: pair.last }
      end
    end

    private

    def original(kind)
      return enabled?(kind) ? "1" : "0" if Change::NOTICE_EVENTS.key?(kind)

      item = rule(kind)
      return kind == BuyerNoticeRules::RETRY ? "" : "unset" unless item.published?
      return item.value ? "important" : "ordinary" unless kind == BuyerNoticeRules::RETRY

      item.value.empty? ? "0" : item.value.join("，")
    end

    def parse(kind, text)
      return text if Change::NOTICE_EVENTS.key?(kind)
      if kind != BuyerNoticeRules::RETRY
        raise Change::Conflict, "请确认提醒是否重要" unless IMPORTANCE.key?(text)
        return text == "important"
      end

      return [] if text.strip == "0"
      parts = text.split(/[,，]/, -1).map(&:strip)
      unless parts.any? && parts.all? { |n| n.match?(/\A[1-9]\d*\z/) }
        raise Change::Conflict, "请按顺序填写每次间隔的分钟数，用逗号分隔。不自动重试请填 0"
      end
      parts.map(&:to_i)
    end

    def verifier = Rails.application.message_verifier("peizhen_booking_settings")
    def purpose(kind) = "buyer-notices:#{@actor.id}:#{kind}"
  end
end
