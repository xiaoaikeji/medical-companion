module Notifications
  class TemplateMessages
    def initialize(app)
      @app = app
      @config = AccountConfiguration.new(app)
    end

    def templates
      raise Error, "请选择微信公众号" unless @app.wechat_official_account?
      Wechat::AccessToken.with_token(@app) { |token| Wechat::OfficialAccountMessageClient.new.templates(token) }
    end

    def self.fields(content)
      content.to_s.scan(/([^\n{}]*)\{\{\s*(\w+)\.DATA\s*\}\}/).map { |label, key| [ key, label.strip.sub(/[:：]\z/, "").presence || key ] }.to_h
    end

    def self.guess(event, key, label)
      return if Appointments::BuyerNotice::EVENTS.key?(event)
      options = EventCatalog.fetch(event).fetch("fields")
      matching = options.find { |_, field| label.include?(field["label"]) || field["label"].include?(label) }
      matching ||= options.find { |_, field| field["type"] == "time" } if key.match?(/\A(time|date)\d*\z/)
      matching&.first || options.keys.first
    end

    def bind!(event:, template_id:, mapping:, revision:, actor:, request: nil)
      definition = EventCatalog.for_templates.fetch(event) { raise Error, "该事件不能绑定微信模板消息" }
      authorize_buyer_event!(actor) if Appointments::BuyerNotice::EVENTS.key?(event)
      template = templates.find { |t| t["template_id"] == template_id } || raise(Error, "请选择本公众号已有的微信模板")
      fields = self.class.fields(template["content"])
      mapping = mapping.to_h.stringify_keys
      unless fields.any? && mapping.keys.sort == fields.keys.sort && mapping.values.all? { |value| definition["fields"].key?(value) }
        raise Error, "请为每个微信字段选择业务数据"
      end
      @config.update!(revision, actor: actor, request: request, action: "notification.template_bind", return_revision: true) do |data|
        binding = { "template_id" => template_id, "title" => template["title"], "fields" => fields, "mapping" => mapping }
        if Appointments::BuyerNotice::EVENTS.key?(event)
          authorize_buyer_event!(actor)
          raise Error, "请先核实公众号状态和接入凭据" unless Appointments::NoticeAccount.verified?(@app.reload)
          raise Error, "请使用能展示办理状态或进度提示的模板，时间字段只能选进度更新时间" unless Appointments::BuyerNotice.valid_mapping?(mapping)
          binding.merge!("revision" => SecureRandom.uuid, "bound_at" => Time.current.iso8601(6),
            "content_digest" => Digest::SHA256.hexdigest(template["content"]))
        end
        data["template_bindings"] ||= {}
        data["template_bindings"][event] = binding
      end
    end

    def unbind!(event:, revision:, actor:, request: nil)
      raise Error, "该事件不能绑定微信模板消息" unless EventCatalog.for_templates.key?(event)
      @config.update!(revision, actor: actor, request: request, action: "notification.template_unbind", return_revision: true) do |data|
        authorize_buyer_event!(actor) if Appointments::BuyerNotice::EVENTS.key?(event)
        data.fetch("template_bindings", {}).delete(event)
      end
    end

    # 只用已确认的绑定生成快照，原预约在渠道请求前另核对模板和收件人。
    def deliver(event:, subject:, recipients:, data:, idempotency_key:, scheduled_at: nil, jump: {}, order_notice: nil)
      if Appointments::BuyerNotice::EVENTS.key?(event) && !(order_notice && subject.is_a?(Order) && jump.empty? && recipients.size == 1)
        raise Error, "订单提醒须由原预约核对后发起"
      end
      definition = EventCatalog.for_templates.fetch(event) { raise Error, "该事件不能绑定微信模板消息" }
      binding = @config.data.dig("template_bindings", event) || raise(Error, "请先为本公众号配置微信模板消息")
      values = data.stringify_keys
      raise Error, "业务数据缺少必要字段" unless definition["fields"].keys.all? { |key| values[key].present? }
      destination = normalize_jump(jump.deep_stringify_keys)
      identities = Array(recipients).map do |recipient|
        id = recipient.respond_to?(:id) ? recipient.id : recipient
        UserApp.for_app(@app).find(id)
      end.uniq(&:id)
      raise Error, "收件人未关注当前公众号" unless identities.all? { |fan| fan.official_account_fan&.subscribed? }
      message = self.class.message(binding, values, destination)
      Notification.transaction do
        identities.map do |identity|
          Notifications.dispatch(event: event, subject: subject, target: { channel_type: "wechat_official_account",
            channel_key: "official_account_#{@app.id}", app_id: @app.id, appid: @app.appid,
            user_app_id: identity.id, label: "#{@app.display_name} · 用户 #{identity.user.user_no}", order_notice: order_notice }.compact,
            messages: [ message ], idempotency_key: idempotency_key, scheduled_at: scheduled_at)
        end
      end
    end

    def self.message(binding, values, destination = {})
      data = binding.fetch("mapping").to_h do |key, value|
        [ key, { "value" => format_value(key, values.fetch(value)) } ]
      end
      { "id" => "template", "type" => "template", "title" => binding["title"], "fields" => binding["fields"],
        "content" => { "template_id" => binding["template_id"], "data" => data }.merge(destination) }
    end

    def self.format_value(key, value)
      type = key.sub(/\d+\z/, "")
      if type.in?(%w[time date])
        time = value.respond_to?(:strftime) ? value : Time.zone.parse(value.to_s)
        raise Error, "业务时间格式无效" unless time
        return time.strftime(type == "date" ? "%F" : "%Y年%m月%d日 %H:%M")
      end
      text = value.to_s.gsub(/[[:cntrl:]]/, " ").strip
      max = { "thing" => 20, "character_string" => 32, "phrase" => 5, "name" => 10 }.fetch(type, 20)
      raise Error, "模板字段内容为空" if text.blank?
      text.first(max)
    rescue ArgumentError
      raise Error, "业务时间格式无效"
    end

    private

    def authorize_buyer_event!(actor)
      raise Error, "当前账号无权配置订单通知" unless Appointments::NoticeAccount.manager?(actor)
    end

    def normalize_jump(jump)
      return {} if jump.empty?
      if jump["url"]
        uri = URI.parse(jump["url"]) rescue nil
        raise Error, "跳转地址无效" unless uri.is_a?(URI::HTTP) && uri.host.present?
        { "url" => jump["url"] }
      elsif jump["miniprogram"].is_a?(Hash)
        mini = jump["miniprogram"]
        raise Error, "跳转小程序或页面无效" unless App.wechat_mini_programs.exists?(appid: mini["appid"]) && mini["pagepath"].is_a?(String) && mini["pagepath"].size.between?(1, 255)
        { "miniprogram" => mini.slice("appid", "pagepath") }
      else
        raise Error, "跳转配置无效"
      end
    end
  end
end
