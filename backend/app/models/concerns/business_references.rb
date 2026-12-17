# Project models register a safe, constant message and an exists? predicate.
# Checks run against persisted references, never request data or a cached count.
module BusinessReferences
  extend ActiveSupport::Concern

  class LookupError < RuntimeError; end
  UNAVAILABLE = "暂时无法核对业务引用，原记录已保留，请稍后重试"

  included do
    class_attribute :business_reference_checks, instance_accessor: false, default: {}.freeze
  end

  class_methods do
    def protect_business_reference(reason, &check)
      raise ArgumentError unless reason.is_a?(String) && reason.present? && check

      self.business_reference_checks = business_reference_checks.merge(check => reason.dup.freeze).freeze
    end
  end

  def business_reference_reason
    self.class.business_reference_checks.each do |check, reason|
      # Only a definite negative permits removal. Never rescue an unavailable lookup as false.
      return reason unless self.class.uncached { check.call(self) }.equal?(false)
    end
    nil
  rescue StandardError
    raise LookupError, UNAVAILABLE, cause: nil
  end
end
