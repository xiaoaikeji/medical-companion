module Notifications
  module EventCatalog
    def self.definitions = @definitions ||= {}

    # 接入项目登记自己的事件与业务字段，收件人由调用者确定。
    def self.register(key, label:, fields:, template_message: true, group_notice: false)
      definitions[key] = { "label" => label, "fields" => fields.deep_stringify_keys, "template_message" => template_message, "group_notice" => group_notice }
    end

    def self.for_templates = definitions.select { |_, definition| definition["template_message"] }

    def self.group_labels
      definitions.select { |_, definition| definition["group_notice"] }.transform_values { |definition| definition.fetch("label") }
    end

    def self.fetch(key) = definitions.fetch(key) { raise Error, "未登记的通知事件" }
  end
end
