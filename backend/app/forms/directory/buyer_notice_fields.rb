module Directory
  # The original booking form saves only edited values. Bind each displayed
  # choice to its publication token so another operator's edits survive.
  class BuyerNoticeFields
    STATUS = { unset: "未设置", unpublished: "原值未发布", invalid: "原值待核实" }.freeze
    IMPORTANCE = { "important" => "重要", "ordinary" => "普通" }.freeze

    def initialize(actor, values: nil, tokens: nil)
      @actor = actor
      @rules = BuyerNoticeRules.read(actor: actor)
      @values, @tokens = values, tokens
    end

    def rule(kind) = @rules.fetch(BuyerNoticeRules::FIELDS.fetch(kind))
    def status(kind) = STATUS[rule(kind).status]
    def value(kind)
      text = @values[kind] if @values.is_a?(ActionController::Parameters)
      text.is_a?(String) ? text : original(kind)
    end

    def token(kind)
      return @tokens[kind] if @tokens.is_a?(ActionController::Parameters)
      verifier.generate([ original(kind), rule(kind).token ], purpose: purpose(kind))
    end

    def edits!
      return {} if @values.nil? && @tokens.nil?
      unless @values.is_a?(ActionController::Parameters) && @tokens.is_a?(ActionController::Parameters) &&
          (@values.keys - BuyerNoticeRules::FIELDS.keys).empty?
        raise Change::Conflict, "请核对重要性和重试间隔"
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
      item = rule(kind)
      return kind == BuyerNoticeRules::RETRY ? "" : "unset" unless item.published?
      return item.value ? "important" : "ordinary" unless kind == BuyerNoticeRules::RETRY

      item.value.empty? ? "0" : item.value.join("，")
    end

    def parse(kind, text)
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
    def purpose(kind) = "buyer-notice-input:#{@actor.id}:#{kind}"
  end
end
