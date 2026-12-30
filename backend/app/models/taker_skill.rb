class TakerSkill < ApplicationRecord
  belongs_to :taker
  belongs_to :skill
  has_many_attached :proofs
  self.filter_attributes += [ :details ]

  RESULTS = %w[待审核 已通过 已驳回 已停用].freeze
  RENEWALS = { "pending" => "续证待审核", "rejected" => "续证已驳回", "approved" => "续证已通过" }.freeze

  ReviewResult = Data.define(:kind, :name, :result, :renewal_result)

  def self.review_results
    select(:skill_id, :status, :expires_at, Arel.sql(<<~SQL.squish)).includes(:skill).order(:id).map do |item|
      jsonb_build_object(
        'reviewed', details->'reviewed',
        'has_proof', jsonb_array_length(details->'attachment_ids') > 0 AND
          jsonb_array_length(details->'attachment_ids') = (
            SELECT count(*) FROM active_storage_attachments a
            WHERE a.record_type = 'TakerSkill' AND a.record_id = taker_skills.id AND a.name = 'proofs'
              AND (details->'attachment_ids') @> to_jsonb(a.id)
          ),
        'renewal', jsonb_build_object('status', details#>'{renewal,status}')
      ) AS details
    SQL
      ReviewResult.new(item.skill.kind, item.skill.name, item.result, item.renewal_result)
    end
  end

  def history = details.fetch("history", [])
  def renewal = details.fetch("renewal", {})
  def renewing? = status == 1
  def pending? = status == 0 || (renewing? && renewal["status"] == "pending")
  def reviewable? = persisted? && skill.enabled? && pending?

  def submittable?
    return false unless skill.enabled?
    return true if new_record? || status == 2

    renewing? && !pending? && (expires_at.present? || result == "待补核" || renewal["status"] == "rejected")
  end

  def proof_ids = details.fetch("attachment_ids", [])
  def renewal_ids = renewal.fetch("attachment_ids", [])
  def manual? = skill.rules["review_required"]
  def needs_proof? = skill.rules["proof_required"]
  def needs_expiry? = skill.rules["expiry_required"]

  def submission_action
    return "submit" if new_record?
    return "resubmit" if status == 2 || renewal["status"] == "rejected"

    "renew"
  end

  def submission_label = { "submit" => "登记", "resubmit" => "补交", "renew" => "续证" }.fetch(submission_action)

  def effective_at?(at)
    status == 1 && skill.enabled? && (expires_at.nil? || expires_at > at) &&
      (!needs_expiry? || expires_at.present?) && (!needs_proof? || proofs_present?) &&
      (!manual? || details["reviewed"] == true)
  end

  def proofs_present?
    details.fetch("has_proof") { proof_ids.any? && (proof_ids - proofs_attachments.map(&:id)).empty? }
  end

  def result
    return "目录已停用" unless skill.enabled?
    return RESULTS.fetch(status) unless status == 1
    return "已到期" if expires_at && expires_at <= Time.current
    return "待补核" unless effective_at?(Time.current)

    details["reviewed"] ? "审核通过" : "免审通过"
  end

  def renewal_result = RENEWALS[renewal["status"]]
end
