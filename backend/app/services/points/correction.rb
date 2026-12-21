module Points
  # Work exclusively from the verified account snapshot, including under the write lock.
  class Correction
    REVERSE = { "manual_add" => "manual_sub", "manual_sub" => "manual_add" }.freeze

    attr_reader :original, :corrected_by

    def initialize(book, id)
      @book = book
      @original = book.operations[id]
      @corrected_by = book.corrections[id]
    end

    def direction = REVERSE[original&.kind]

    def original_adjustment?
      direction && original.source == "admin" && original.actor_id && !original.reference_id
    end

    def unavailable_reason
      return "原操作无效，请返回明细核对" unless original
      return "只能纠正原人工调整记录" unless original_adjustment?
      return "该笔已纠正，关联操作 ##{corrected_by.id}" if corrected_by
      return "可用#{Points.label}不足，无法等额扣减" if direction == "manual_sub" && original.amount > @book.available
      "纠正后超出#{Points.label}记账范围" if direction == "manual_add" && @book.net + original.amount > MAX
    end

    def attributes
      reason = unavailable_reason
      raise Conflict, reason if reason

      { direction: direction, amount: original.amount, correction_id: original.id }
    end

    def verify!(direction:, amount:)
      expected = attributes
      unless expected[:direction] == direction && expected[:amount] == amount
        raise Conflict, "原操作方向或数量不符，请返回明细核对"
      end
    end
  end
end
