module Api
  module MiniProgram
    module PatientDocumentInput
      private

      # Only one named, log-filtered field per request. A missing or blank
      # field must never be interpreted as the user's instruction to clear.
      def document_field(body, clear: false)
        field = Patient::DOCUMENTS.values.find { |key| body.key?(key.to_s) }
        return unless field
        value = body[field.to_s]
        return field if clear && value.nil?
        field if value.is_a?(String) && value.present? && value.length <= 32 && !value.match?(/[[:cntrl:]]/)
      end
    end
  end
end
