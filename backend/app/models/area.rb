class Area < ApplicationRecord
  belongs_to :parent, class_name: "Area", optional: true
  has_many :children, class_name: "Area", foreign_key: :parent_id, inverse_of: :parent, dependent: :restrict_with_error

  # Only the reviewed import path may create a hierarchy; maintenance cannot re-parent nodes.
  attr_readonly :src, :src_id, :parent_id
  validates :src, :src_id, :name, :fullname, presence: true

  has_many :hospitals, dependent: :restrict_with_error
  scope :opened, -> { where(enabled: true) }
  scope :by_position, -> { order(:sort, :id) }
  validates :sort, numericality: { only_integer: true, in: 0..2_147_483_647, message: "请填写非负整数" }
  normalizes :note, with: ->(value) { value.strip.presence }

  def covered_by = lineage.reverse.find(&:enabled?)

  def self.matching(text)
    return all if text.blank?

    word = sanitize_sql_like(text.strip)
    pinyin = word.gsub(/[|[:space:]]/, "")
    return none if pinyin.empty?

    where("name ILIKE :term OR fullname ILIKE :term OR REPLACE(pinyin, '|', '') ILIKE :pinyin OR src_id::text = :code",
      term: "%#{word}%", pinyin: "%#{pinyin}%", code: word)
  end

  def self.subtree_ids(root)
    # Breadth first, no fixed number of levels or assumptions about municipalities.
    found = Set.new([ root.id ])
    frontier = [ root.id ]
    while frontier.any?
      frontier = Area.where(parent_id: frontier).pluck(:id).reject { |id| found.include?(id) }
      found.merge(frontier)
    end
    found.to_a
  end

  def lineage
    result = [ self ]
    seen = Set.new([ id ])
    while (ancestor = result.first.parent)
      raise ArgumentError, "地区父链成环" unless seen.add?(ancestor.id)
      result.unshift(ancestor)
    end
    result
  end

  def full_path = lineage.map(&:fullname).join(" / ")
end
