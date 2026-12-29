class Order < ApplicationRecord
  STATES = { "coordinating" => "待客服协调", "pending_payment" => "待支付", "pending_settlement" => "待权益结清", "pending_confirmation" => "待确认",
    "scheduled" => "待服务", "in_service" => "服务中", "pending_completion" => "待用户确认完成",
    "completed" => "已完成", "cancelled" => "已取消" }.freeze
  PAYMENTS = { "unpaid" => "未支付", "paying" => "支付中", "paid" => "已支付",
    "covered" => "权益结清", "closed" => "未付关闭" }.freeze
  PAYMENT_LABELS = PAYMENTS.merge("settling" => "待权益结清", "review" => "待核账").freeze
  REFUNDS = { "none" => "无退款", "processing" => "退款中", "partial" => "部分退款", "full" => "全部退款" }.freeze

  has_many_attached :compensation_photos
  has_many_attached :complaint_photos
  has_many_attached :arrival_photos
  has_many_attached :feedback_photos
  belongs_to :user
  belongs_to :app
  belongs_to :patient
  belongs_to :service
  belongs_to :area
  belongs_to :hospital, optional: true
  belongs_to :taker, optional: true
  attr_readonly :app_id, :user_id, :order_no, :service_id, :snapshot, :idempotency_key, :request_digest
  self.filter_attributes += [ /\Apayment\z/ ] + %i[refund checkout snapshot details idempotency_key request_digest]
  scope :appointments, -> { where("details->>'kind' IS DISTINCT FROM 'overtime'") }
  scope :supplements, -> { where("details->>'kind' = 'overtime'") }
  scope :for_parents, ->(ids) { supplements.where("details->>'parent_order_id' IN (?)", Array(ids).map(&:to_s)) }
  scope :unfinished, -> { where.not(status: %w[completed cancelled]) }

  validates :order_no, format: { with: BusinessNumber::FORMAT }, on: :create
  validates :idempotency_key, format: { with: /\A[a-zA-Z0-9_-]{1,64}\z/ }
  validates :status, inclusion: { in: STATES.keys }
  validates :payment_status, inclusion: { in: PAYMENTS.keys }
  validates :refund_status, inclusion: { in: REFUNDS.keys }
  validate :check_origin
  validate :preserve_contacts, if: :will_save_change_to_details?
  validate :preserve_benefit_reviews, on: :update, if: :will_save_change_to_details?
  validate :preserve_checkout, on: :update
  validate :preserve_payment, on: :update
  validate :preserve_refund_approval, on: :update, if: -> { has_attribute?(:refund) && will_save_change_to_refund? }
  validate :check_people
  validate :preserve_supplement, on: :update
  validate :preserve_compensation, on: :update, if: :will_save_change_to_details?
  validate :preserve_reviews, on: :update, if: :will_save_change_to_details?
  validate :preserve_complaints, on: :update, if: :will_save_change_to_details?
  validate :preserve_commission, on: :update, if: :will_save_change_to_details?
  validate :preserve_start, on: :update
  after_update :schedule_commission, if: :saved_change_to_details?
  before_destroy { throw :abort }

  def self.origin_for(app)
    { "platform" => app.provider, "appid" => app.appid, "name" => app.nickname.presence || "微信小程序 ##{app.id}" }
  end

  def serializable_hash(*) = { "id" => id, "order_no" => order_no }
  def supplement? = details["kind"] == "overtime"
  def parent_order_id = details["parent_order_id"]
  def item = snapshot.fetch("item")
  def source = details.fetch("source")
  def location = snapshot.fetch("location")
  def fulfillment = details.fetch("fulfillment", {})
  def assignment = details.fetch("assignment", {})
  def coordination = assignment["coordination"] || {}

  # The submitted contact is part of the immutable order origin. Subsequent
  # changes apply only to this appointment, including after reassignment.
  def latest_contact_change
    history = details.fetch("contact_history", [])
    raise KeyError unless history.is_a?(Array)
    return if history.empty?

    last = history.last
    raise KeyError unless last.is_a?(Hash) && last["user_id"] == user_id && last["version"].is_a?(Integer) &&
      last["version"].between?(1, lock_version) && last["contact"].is_a?(Hash) && last["remark"].is_a?(String)
    last
  end

  def current_contact = (latest_contact_change || details).fetch("contact")
  def current_remark = (latest_contact_change || details).fetch("remark", "")

  def invited?(attempt)
    status == "pending_confirmation" && taker_id.present? && assignment["status"] == "invited" &&
      assignment["invited_taker_id"] == taker_id &&
      attempt.is_a?(String) && attempt.present? && assignment["attempt_no"] == attempt
  end

  def invitation_due = Time.zone.iso8601(assignment.fetch("deadline"))

  def active_invitation?(attempt)
    invited?(attempt) && invitation_due > Time.current
  end
  def compensation = fulfillment.dig("compensations", cancellation["taker_user_id"].to_s)
  def cancellation = details.fetch("cancellation", {})
  def refund_items = self[:refund].to_h.fetch("items", [])
  def overtime_refunds = refund_items.select { |item| item.is_a?(Hash) && item["kind"] == "overtime" }
  def pass_returns = details.dig("redemption", "items") || []
  def benefit_reviews = details.dig("benefit_review", "items") || []
  def service_refunds = refund_items.select { |item| item.is_a?(Hash) && item["kind"] == "service" }
  def service_refund_pending? = service_refunds.any? { |item| item["status"] == "requested" }
  def service_refund_approved? = service_refunds.any? { |item| item["status"] == "approved" }
  def service_refund_rejected? = service_refunds.any? { |item| item["status"] == "rejected" }
  def cancellation_request = refund_items.reverse_each.find { |item| item.is_a?(Hash) && item["kind"] == "cancellation" }

  def cash_refund_pending?
    status == "cancelled" && paid > refunded && details.dig("unfulfilled", "refund_due").to_i.positive? &&
      (cancellation_request ? cancellation_request["status"] == "requested" : refund_status == "none")
  end

  def amount_due = priced? ? payable : nil

  # A conflicting receipt can arrive after either settlement or closure.
  # Keep the recorded outcome separate from the current reconciliation label.
  def payment_review?
    payment["issue"] != "processing" && (payment_status == "paying" || !payment["issue"].nil?)
  end

  def reported_paid
    return paid if payment_status == "paid"
    paid unless payment_status == "paying" || payment_review?
  end

  def payment_label_key
    return "review" if payment_review?
    return "settling" if status == "pending_settlement"
    payment_status
  end

  def self.by_payment(key)
    case key
    when nil then all
    when "review"
      where("payment->>'issue' IS DISTINCT FROM 'processing' AND (payment_status = 'paying' OR payment->>'issue' IS NOT NULL)")
    when "paying" then where(payment_status: key).where("payment->>'issue' = 'processing'")
    else
      rows = where("payment->>'issue' IS NULL")
      return rows.where(status: "pending_settlement") if key == "settling"
      rows.where(payment_status: key).where.not(status: "pending_settlement")
    end
  end

  def payment_open?(now = Time.current)
    !!(checkout && status == "pending_payment" && payment_status == "unpaid" && payable.positive? && expires_at && now < expires_at &&
      !payment["closing"] && !payment["issue"] && !payment["transaction_no"])
  end

  private

  def preserve_supplement
    return unless details_in_database["kind"] == "overtime"
    keys = %w[kind parent_order_id extra_minutes]
    if details.slice(*keys) != details_in_database.slice(*keys) || will_save_change_to_scheduled_at? || taker_id
      errors.add(:base, "请保留原补款单、时段和承接依据")
    end
  end

  def preserve_compensation
    history = details_in_database.dig("fulfillment", "compensations")
    claims = fulfillment["compensations"]
    return unless history || claims

    key = cancellation["taker_user_id"].to_s
    valid = status == "cancelled" && claims.is_a?(Hash) && claims.keys == [ key ] && !key.empty? &&
      compensation.is_a?(Hash) && compensation["user_id"] == cancellation["taker_user_id"] &&
      compensation["taker_id"] == cancellation["taker_id"] && compensation["attempt_no"] == cancellation["attempt_no"] &&
      compensation["attachment_ids"].present? && Appointments::CompensationCase.snapshot(details_in_database) == Appointments::CompensationCase.snapshot(details)
    old = history&.fetch(key, nil)
    valid &&= if history.nil?
      compensation["status"] == "pending"
    elsif old == compensation
      true
    elsif old && old["status"] == "pending" && compensation["status"].in?(%w[approved rejected])
      compensation.except("status", "reason", "reviewer_id", "reviewed_at", "amount_cents", "fund_id") == old.except("status") &&
        compensation.values_at("reason", "reviewer_id", "reviewed_at").all?(&:present?) &&
        (compensation["status"] == "approved" ? Fund.exists?(id: compensation["fund_id"], kind: Fund::COMPENSATION, order_id: id,
          user_id: compensation["user_id"], amount: compensation["amount_cents"]) : !compensation.key?("amount_cents") && !compensation.key?("fund_id"))
    end
    errors.add(:base, "请保留补偿申请、原承接人和核准凭证") unless valid
  end

  def schedule_commission
    return if Rails.env.development? || status != "completed"
    previous, current = saved_change_to_details.map { |data| data["commission"] }
    return unless current && current["status"] == "pending" && current != previous

    AppointmentCommissionWorker.enqueue(id, current["settle_at"])
  end

  def preserve_reviews
    details_in_database.fetch("review_controls", {}).each do |direction, previous|
      current = details.dig("review_controls", direction)
      unless current && Review.preserved?(previous, current)
        errors.add(:base, "请保留原评价、各版检测和处理依据")
      end
    end
  end

  def preserve_complaints
    unless Appointments::ComplaintCase.preserved?(details_in_database, details)
      errors.add(:base, "请保留原投诉、处理经过和关联凭据")
    end
  end

  def preserve_commission
    original = details_in_database["commission"]
    return unless original

    events = details.fetch("recovery_events", [])
    previous = details_in_database.fetch("recovery_events", [])
    if events != previous || details["recovery_approved_cents"] != details_in_database["recovery_approved_cents"]
      unless original["status"].in?(%w[paid settled]) && events.is_a?(Array) && events.length == previous.length + 1 &&
          events.take(previous.length) == previous && Appointments::RecoveryBook.read(self)
        errors.add(:base, "请保留核准、扣款和冲正依据")
      end
    end
    current = details["commission"]
    history = details_in_database.fetch("commission_adjustments", [])
    if !current || original.slice("basis", "settle_at", "taker_id") != current.slice("basis", "settle_at", "taker_id") ||
        details_in_database["commission_payee_id"] != details["commission_payee_id"] ||
        details.fetch("commission_adjustments", []).take(history.length) != history ||
        (original["status"].in?(%w[paid settled void]) && original != current) ||
        (current["status"].in?(%w[paid settled]) && original["status"] != current["status"] && !Fund.exists?(kind: Fund::COMMISSION, order_id: id, user_id: details["commission_payee_id"], amount: current["cents"]))
      errors.add(:base, "请保留原佣金依据、收款账号和到账记录")
    end
  end

  def preserve_start
    ended = details_in_database.dig("fulfillment", "ended_at")
    if (ended && details_in_database.dig("fulfillment", "started_at") && (fulfillment["ended_at"] != ended || !status.in?(%w[pending_completion cancelled completed]))) ||
        (completed_at_in_database && (will_save_change_to_completed_at? || will_save_change_to_status?)) ||
        (status_in_database == "cancelled" && will_save_change_to_status?)
      errors.add(:base, "请保留实际结束时间与最终结案结果")
    end
    previous = details_in_database.dig("fulfillment", "started_at")
    if previous && (fulfillment["started_at"] != previous || (status == "cancelled" && !details_in_database.dig("fulfillment", "ended_at")))
      errors.add(:base, "已开始服务，请保留起点并转人工核实")
    end
  end

  def preserved_refund_request?(entry, item)
    return true if entry == item
    return false unless entry["status"] == "requested" && item["status"].in?(%w[approved rejected]) &&
      item["review_note"].present? && item["reviewer_id"].present? && item["reviewed_at"].present? &&
      item["applied_cents"] == entry["amount_cents"]
    original = entry.except("status", "amount_cents")
    return false unless item.except("status", "amount_cents", "applied_cents", "approval", "review",
      "reviewer_id", "review_note", "reviewed_at", "responsibility") == original
    return item["amount_cents"] == entry["amount_cents"] && !item["approval"] if item["status"] == "rejected"

    item["amount_cents"].is_a?(Integer) && item["amount_cents"].positive? &&
      item["amount_cents"] == item.dig("approval", "actions", "amount_cents") &&
      item["amount_cents"] <= item.dig("review", "cash", "ceiling_cents").to_i
  end

  def preserve_benefit_reviews
    prior = details_in_database["redemption"]
    if prior && prior != details["redemption"]
      history = prior.fetch("items")
      original = history.last
      item = pass_returns[history.size - 1]
      valid = if original["status"] == "requested"
        pass_returns.size == history.size && item && item["status"].in?(%w[succeeded rejected]) &&
          item.except("review", "approval", "review_note", "reviewed_at", "reviewer_id", "applied", "status") == original.except("status") &&
          item["reviewer_id"] && item["reviewed_at"] && item["review_note"]
      else
        original["status"] == "rejected" && item == original && pass_returns.size == history.size + 1 && pass_returns.last["status"] == "requested"
      end
      errors.add(:base, "请保留原退次申请及审核凭证") unless valid && history[0...-1] == pass_returns.take(history.size - 1)
    end
    previous = details_in_database.dig("benefit_review", "items") || []
    previous.each_with_index do |entry, index|
      item = benefit_reviews[index]
      next if item == entry
      if item && entry["status"] == "requested" && item["status"].in?(%w[succeeded pending rejected]) &&
          item.except("review", "approval", "review_note", "reviewed_at", "reviewer_id", "responsibility",
            "applied", "follow_up", "replacement_coupon_id", "status") == entry.except("status") &&
          item["review_note"] && item["reviewer_id"] && item["reviewed_at"]
        next
      end
      if item && entry["status"] == "pending" && item["status"].in?(%w[pending succeeded]) &&
          item.except("applied", "follow_up", "status", "replacement_coupon_id") == entry.except("applied", "follow_up", "status", "replacement_coupon_id") &&
          entry["applied"].all? { |key, fact| item.dig("applied", key) == fact } &&
          (!entry["replacement_coupon_id"] || entry["replacement_coupon_id"] == item["replacement_coupon_id"])
        next
      end
      errors.add(:base, "请保留原权益申请、核准依据和办理凭证")
    end
  end

  def preserve_refund_approval
    refund_in_database.fetch("items", []).each do |entry|
      if entry.is_a?(Hash) && entry["kind"].in?(%w[service overtime]) && !entry["approval"]
        matches = refund_items.select { |item| item.is_a?(Hash) && item["refund_no"] == entry["refund_no"] }
        unless matches.one? && preserved_refund_request?(entry, matches.first)
          errors.add(:base, "请保留服务退款原申请和依据")
        end
        next
      end
      next unless entry.is_a?(Hash) && entry["approval"] && entry["kind"].in?(%w[cancellation service overtime])
      matches = refund_items.select { |row| row.is_a?(Hash) && row["refund_no"] == entry["refund_no"] }
      saved = entry.except("status", "issue", "follow_up")
      allowed = case entry["status"]
      when "approved" then %w[approved processing]
      when "processing" then %w[processing succeeded failed]
      else [ entry["status"] ]
      end
      current = matches.first
      additions = %w[attempted attempted_at submitted_at channel_refund_no channel_state payer_refund_cents refunded_at
        verified_at failure_reason issue follow_up applied replacement_coupon_id]
      additions << "dispatch_basis" if entry["kind"] == "overtime" && entry["status"] == "approved"
      fixed = saved.except("channel_state", "applied")
      unless matches.one? && current["kind"] == entry["kind"] && current.slice(*fixed.keys) == fixed && allowed.include?(current["status"]) &&
          (current.keys - entry.keys - additions).empty? && (entry["applied"] || {}).all? { |k, v| current.dig("applied", k) == v } &&
          (!entry["status"].in?(%w[succeeded failed]) || current["channel_state"] == entry["channel_state"])
        errors.add(:base, "已核准的退款方案不能覆盖")
      end
    end
  end

  def preserve_payment
    original = payment_in_database
    return unless payment_no_in_database || original["covered_at"] || original["closed_at"]

    fixed = %w[channel version config_ref mch_id appid app_id payer_id identity_id]
    fixed += %w[checkout_request covered_at closed_at].select { |key| original.key?(key) }
    fixed += %w[transaction_no paid_cents paid_at] if original["transaction_no"]
    if will_save_change_to_payment_no? || original.slice(*fixed) != payment.slice(*fixed) ||
        (payment_status_in_database.in?(%w[paid covered closed]) &&
          (will_save_change_to_payment_status? || will_save_change_to_paid? || will_save_change_to_paid_at?))
      errors.add(:base, "请保留原付款身份和交易凭据")
    end
  end

  def preserve_checkout
    return unless checkout_in_database
    if will_save_change_to_checkout? || will_save_change_to_expires_at? || will_save_change_to_payable? || will_save_change_to_priced?
      errors.add(:base, "请保留已确认的价格、权益及付款截止时间")
    end
  end

  def preserve_contacts
    previous = new_record? ? {} : details_in_database
    unless new_record? || details.slice("remark") == previous.slice("remark")
      errors.add(:base, "请保留下单时的备注")
    end
    return if details.slice("contact_history") == previous.slice("contact_history")

    history = details["contact_history"]
    prior = previous.fetch("contact_history", [])
    return if persisted? && !supplement? && prior.is_a?(Array) && history.is_a?(Array) && history.length == prior.length + 1 &&
      history.take(prior.length) == prior && history.last.is_a?(Hash) &&
      history.last["version"] == lock_version + 1 && history.last["user_id"] == user_id &&
      history.last["contact"].is_a?(Hash) && history.last["contact"].keys.sort == %w[name phone] &&
      history.last["remark"].is_a?(String) && history.last["at"].present?

    errors.add(:base, "请保留本单联系人变更记录")
  end

  def check_origin
    if new_record?
      unless app&.code_capable? && app.accessible? && details["source"] == Order.origin_for(app) &&
          UserApp.for_app(app).exists?(user_id: user_id, status: "active")
        errors.add(:base, "请核对订单来源")
      end
    elsif will_save_change_to_details?
      fields = %w[source contact emergency_contact address hospital_name]
      errors.add(:base, "请保留下单时确认的资料") if details.slice(*fields) != details_in_database.slice(*fields)
    end
  end

  def check_people
    errors.add(:base, "请核对服务对象") unless patient && patient.user_id == user_id && !(new_record? && patient.deleted_at)
    # A later rebind cannot change or invalidate an already completed assignment.
    if completed_at_in_database
      errors.add(:base, "完单后不能更换承接人") if will_save_change_to_taker_id?
      return
    end
    if taker_id && (!taker&.user_id || taker.user_id == user_id)
      errors.add(:base, "下单用户不能承接本单")
    end
  end
end
