class Patient < ApplicationRecord
  DOCUMENTS = { 1 => :id_number, 2 => :insurance_number }.freeze
  LABELS = { 1 => "身份证", 2 => "医保卡" }.freeze
  REVISIONS = { 1 => :id_revision, 2 => :insurance_revision }.freeze
  PROFILE = %w[emergency_contact languages mobility care_needs].freeze

  belongs_to :user
  attr_readonly :user_id
  encrypts :id_number, :insurance_number
  self.filter_attributes += %i[name birthday phone profile relationship id_number insurance_number]
  scope :active, -> { where(deleted_at: nil) }
  scope :archived, -> { where.not(deleted_at: nil) }
  scope :for_admin, -> {
    active.select(:id, :user_id, :created_at, :updated_at,
      "LEFT(patients.name, 1) AS surname", "relationship = '本人' AS self_record",
      "id_number IS NOT NULL AS has_id", "insurance_number IS NOT NULL AS has_insurance")
  }

  normalizes :name, :relationship, :phone, :insurance_number, with: ->(s) { s.strip.presence }
  normalizes :id_number, with: ->(s) { s.strip.sub(/x\z/, "X").presence }
  validates :name, presence: true, length: { maximum: 100 }
  validates :relationship, :phone, length: { maximum: 30 }, allow_nil: true
  validates :birthday, comparison: { less_than_or_equal_to: -> { Date.current } }, allow_nil: true
  validate :check_profile
  validate :check_document_copies
  validate :check_active, unless: :deleted_at?
  before_save :advance_revisions
  before_destroy { throw :abort }

  def serializable_hash(*) = { "id" => id }

  def age_on(date)
    return unless birthday && date >= birthday

    years = date.year - birthday.year
    years - (birthday.advance(years: years) > date ? 1 : 0)
  end

  def document_tail(type)
    number = public_send(DOCUMENTS.fetch(type))
    return unless number

    number.length > 4 ? "••••#{number.last(4)}" : "••••"
  end

  private

  def check_profile
    valid = profile.is_a?(Hash) && (profile.keys - PROFILE).empty? && profile.all? do |key, value|
      case key
      when "emergency_contact"
        value.is_a?(Hash) && value.keys.sort == %w[name phone] && value.values.all? { |v| v.is_a?(String) && v.present? }
      when "mobility"
        value.is_a?(String)
      else
        value.is_a?(Array) && value.all? { |v| v.is_a?(String) }
      end
    end
    errors.add(:base, "请核对档案偏好及紧急联系人的姓名和电话") unless valid
  end

  def check_document_copies
    # Never duplicate a document in unencrypted profile/contact fields.
    text = [ name, phone, relationship, profile.to_json ].compact
    DOCUMENTS.each_value do |field|
      [ self[field], attribute_in_database(field) ].compact.uniq.each do |number|
        if text.any? { |value| value.downcase.include?(number.downcase) }
          errors.add(:base, "证件号码只能填写在对应的证件栏")
          return
        end
      end
    end
  end

  def check_active
    adding = new_record? || deleted_at_in_database.present?
    return unless adding || will_save_change_to_id_number?

    # All entry points lock the account before checking the active set. Compare
    # only this small set in memory, never issue a predicate on ciphertext.
    User.lock.find(user_id)
    others = self.class.active.where(user_id: user_id).where.not(id: id)
    if adding
      row = Setting.lock("FOR SHARE").find_by(key: "booking")
      limit = row ? Directory.patient_limit(row) : Directory::PATIENT_LIMIT
      errors.add(:base, "已达家庭档案上限，请先管理已有档案") if others.count >= limit
    end
    if id_number && others.where.not(id_number: nil).select(:id, :id_number).any? { |other| other.id_number == id_number }
      errors.add(:base, "身份证号已绑定，请查看已有档案")
    end
  end

  def advance_revisions
    DOCUMENTS.each do |type, field|
      key = REVISIONS.fetch(type)
      self[key] += 1 if will_save_change_to_attribute?(field) || will_save_change_to_deleted_at?
    end
  end
end
