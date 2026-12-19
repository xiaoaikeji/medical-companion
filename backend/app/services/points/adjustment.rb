module Points
  class Adjustment
    include ActiveModel::Model
    attr_accessor :amount, :direction, :remark, :correction_id
    validates :direction, inclusion: { in: %w[manual_add manual_sub], message: "请选择调整方向" }
    validates :amount, format: { with: /\A[1-9]\d{0,9}\z/, message: "请填写正整数" }
    validate { errors.add(:remark, "请填写文字说明") if remark.present? && !remark.is_a?(String) }
    validates :remark, presence: { message: "请填写调整原因" }, length: { maximum: 300, message: "最多 300 字" }
    validates :correction_id, format: { with: /\A[1-9]\d{0,18}\z/, allow_blank: true, message: "请填写原操作编号" }

    def delta = direction == "manual_add" ? amount.to_i : -amount.to_i

    def check(book)
      return false unless valid?

      errors.add(:amount, "超出记账范围") if amount.to_i > MAX || book.net + delta > MAX
      errors.add(:amount, "可用数量不足") if delta.negative? && -delta > book.available
      if correction_id.present?
        original = book.operations[correction_id.to_i]
        opposite = direction == "manual_sub" ? "manual_add" : "manual_sub"
        unless original&.kind == opposite && original.amount == amount.to_i
          errors.add(:correction_id, "请核对原人工操作、方向和数量")
        end
      end
      errors.empty?
    end

    def attributes
      { direction: direction, amount: amount.to_i, remark: remark.strip, correction_id: correction_id.presence&.to_i }
    end
  end
end
