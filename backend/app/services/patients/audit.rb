module Patients
  module Audit
    ACTIONS = {
      "patient.create" => "新增家庭档案", "patient.edit" => "修改家庭档案", "patient.unmark" => "取消本人标记",
      "patient.archive" => "删除家庭档案", "patient.restore" => "恢复家庭档案",
      "patient.grant" => "授权本单资料", "patient.revoke" => "撤销本单授权",
      "patient.read" => "查看证件号码", "patient.invalidate" => "撤销关联授权"
    }.freeze
    REASONS = { "unused" => "不再使用", "duplicate" => "重复建档", "mistake" => "误操作", "needed" => "重新使用",
      "replace" => "更换本人档案", "correct" => "证件变更", "owner" => "建档人核验", "fulfill" => "本单服务需要" }.freeze
    FIELDS = { "name" => "姓名", "gender" => "性别", "birthday" => "出生日期", "phone" => "联系电话",
      "relationship" => "本人标记或关系", "profile" => "联系与照护偏好", "id_number" => "身份证", "insurance_number" => "医保卡" }.freeze

    def self.write!(action, user, patient, fields: [], reason: nil, order_id: nil, type: nil)
      details = { fields: fields & FIELDS.keys, cause: reason, order_id: order_id, document_type: type }.compact
      Log.record!(source: "user", category: "patients", action: "patient.#{action}", actor: user, target: patient, details: details)
    end

    def self.rows(details)
      return {} unless details.is_a?(Hash)

      fields = FIELDS.values_at(*Array(details["fields"]).grep(String)).compact.uniq
      order = details["order_id"]
      { "业务订单" => ("##{order}" if order.is_a?(Integer) && order.positive?),
        "资料项目" => Patient::LABELS[details["document_type"]], "操作原因" => REASONS[details["cause"]],
        "变更字段" => fields.join("、").presence }.compact
    end
  end
end
