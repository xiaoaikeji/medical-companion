module Appointments
  # The original booking and any later edit use the very same input rules.
  module ContactFields
    private

    def contact(value)
      raise Intake::Invalid, "请核对本单联系人" unless value.is_a?(Hash) && value.keys.to_set == %i[name phone].to_set

      phone = plain_text(value[:phone], 30)
      raise Intake::Invalid, "请核对本单电话" unless phone.match?(/\A\+?\d[\d ()-]*\d\z/) && phone.count("0-9").between?(5, 15)
      { "name" => plain_text(value[:name], 100), "phone" => phone }
    end

    def plain_text(value, limit)
      raise Intake::Invalid unless value.is_a?(String) && value.strip.size.between?(1, limit)
      value.strip
    end

    def reject_document_copies!(patient, payload)
      body = payload.to_json.downcase
      raise Intake::Invalid if body.match?(/(?<!\d)\d{17}[\dx](?!\d)/)
      Patient::DOCUMENTS.each_value do |field|
        number = patient.public_send(field)
        raise Intake::Invalid, "订单不能保存证件号码" if number && (body.include?(number.downcase) || (block_given? && yield(number)))
      end
    end
  end
end
