module PeizhenPlans
  module_function

  def terms(input, admin, offer)
    options = Catalog.options(admin: admin)
    groups = {}
    previous = offer.terms || {}
    inactive = {}
    references = {}
    input.fetch("groups", {}).each_value do |group|
      next if group["remove"] == "1"
      name = group["title"].to_s.strip
      raise Marketing::Error, "组名为空或重复" if name.blank? || groups.values.any? { |g| g["title"] == name }
      key = group["key"].presence
      if key && (!offer.terms&.dig("groups", key) || groups.key?(key))
        raise Marketing::Error, "兑换组已变更，请刷新"
      end
      key ||= SecureRandom.uuid
      ids = options.verify!(group["items"])
      details = Service.where(code: ids).pluck(:code, :duration, :name)
      duration = Marketing::Configuration.integer(group["minutes"]) if group["minutes"].present?
      raise Marketing::Error, "服务时长与本组约定不一致" if duration && details.any? { |_, n, _| duration != n }
      reference = nil
      if input["unequal"] == "0"
        old = previous.dig("groups", key, "reference_cents") || previous.dig("inactive", "references", key)
        amount = retained(group["retained_reference"], old) { |value| Marketing::Configuration.cents(value) }
        references[key] = amount if amount
      elsif group["reference"].present?
        reference = Marketing::Configuration.cents(group["reference"])
      end
      raise Marketing::Error, "请填写正数退款参考价值" if reference == 0
      groups[key] = { "title" => name, "items" => ids, "units" => Marketing::Configuration.integer(group["units"]),
        "minutes" => duration, "reference_cents" => reference, "durations" => details.to_h { |code, n, _| [ code, n ] },
        "names" => details.to_h { |code, _, title| [ code, title ] } }.compact
    end
    raise Marketing::Error, "至少保留一组可兑换服务" if groups.empty?
    values = groups.values.map { |g| g["reference_cents"] }
    if (values.compact.any? || input["unequal"] == "1") && values.include?(nil)
      raise Marketing::Error, "不同价值的组合须填写每组单次参考价值"
    end
    activation = input["activation"]
    raise Marketing::Error, "请选择生效方式" unless activation.in?(%w[purchase first])
    raise Marketing::Error, "购买生效的卡不能转赠" if activation == "purchase" && input["gift"] == "1"
    price = Marketing::Configuration.cents(input["price"])
    raise Marketing::Error, "请填写正数售价" unless price.positive?
    limit = Marketing::Configuration.duration(input["activate_days"]) if activation == "first" && input["activate_days"].present?
    inactive["references"] = references if references.any?
    if activation == "purchase"
      old = previous["activate_days"] || previous.dig("inactive", "activate_days")
      days = retained(input["retained_days"], old) { |value| Marketing::Configuration.duration(value) }
      inactive["activate_days"] = days if days
      gift = input.fetch("retained_gift") { previous["gift"] || previous.dig("inactive", "gift") }
      inactive["gift"] = true if [ true, "1" ].include?(gift)
    end
    points = if Points.enabled?
      { "redeem" => input["redeem"] == "1", "reward_enabled" => input["reward_enabled"] == "1" }
    else
      { "redeem" => previous["redeem"] == true, "reward_enabled" => previous["reward_enabled"] == true }
    end
    { "inactive" => inactive.presence, "groups" => groups, "price" => price, "days" => Marketing::Configuration.duration(input["days"]),
      "activation" => activation, "activate_days" => limit, "gift" => input["gift"] == "1",
      "unequal" => input["unequal"] == "1" }.merge(points).compact
  end

  # Optional editor defaults never enter sale, refund or redemption snapshots.
  def retained(value, previous)
    return previous if value.nil?
    return if value.blank?

    number = yield(value)
    number.positive? ? number : previous
  rescue Marketing::Error
    previous
  end

  def quote(offer, user, rules, due, coupon, use_points)
    offer.check_capacity!(user)
    options = Catalog.options
    rules["groups"].each_value do |group|
      options.verify!(group["items"])
      current = Service.where(code: group["items"]).to_h do |service|
        service.bookable!
        [ service.code, service.duration ]
      end
      raise Marketing::Error, "服务时长有变，请重新核对方案" unless current == group["durations"]
    end
    rules["reward"] = 0
    if Points.enabled?
      policy = Points::Settings.current
      rules["reward"] = policy.effective["reward"] if rules["reward_enabled"]
      rules["point_version"] = policy.revision
      if rules["redeem"] && use_points && (!coupon || coupon.snapshot["points"])
        units, cents = PeizhenMarketing.convert(policy.effective.merge("redeem" => true), due, Points::Book.read(user).available)
        rules.merge!("points" => units, "offset" => cents)
      end
    end
    rules.merge("due" => due - rules["offset"].to_i)
  end

  def eligibility(card, bucket, item, at)
    deadline = card.expires_at || card.activate_by
    return "预约开始时间超过使用或激活期限" if deadline && at >= deadline
    service = Service.find_by!(code: item)
    service.bookable!(redemption: true)
    return "与购卡约定的时长不符" unless card.groups.dig(bucket, "durations", item) == service.duration
    nil
  rescue Catalog::Error, ActiveRecord::RecordNotFound
    "服务已暂停"
  end

  def check_order_access!(order, actor)
    scope = Admins::UserAccess.new(Admin.find(actor.id))
    raise Marketing::Denied unless scope.users.exists?(order.user_id) && (!order.app_id || scope.apps.exists?(order.app_id))
  end

  # Verify current eligibility at start without reapplying the advance booking window.
  def check_start!(row, at, staff)
    Category.synchronize!(shared: true)
    service = Service.lock("FOR SHARE").find_by!(code: row.item)
    hold = MarketingEvent.find_by!(action: "hold", kind: "plan", pass_entry: row)
    slot = hold.facts.fetch("slot")
    selected = slot.fetch("selected_skill_ids", [])
    Skill.where(id: service.requirements.flatten | selected).order(:id).lock("FOR SHARE").load
    service.bookable!(redemption: true)
    return if !staff && service.rules["no_skill_required"] && selected.empty? &&
      !service.rules["manual_approval_required"] && !slot["staff"]

    if slot.dig("staff", "taker_id")
      raise Catalog::Error, "请核对实际承接人" unless staff.is_a?(Hash) && Directory.id(staff[:taker_id]) == Directory.id(slot.dig("staff", "taker_id"))
    end
    staff = staff.merge(buyer_id: hold.user_id) if staff.is_a?(Hash) && staff.key?(:taker_id)
    ServiceBooking.check_staff!(service, staff, selected, at, hold.result.fetch("extra_minutes", 0))
  end

  def verify_return!(entry, actor, review)
    original = Order.appointments.lock.find_by(order_no: entry.number)
    return unless original
    raise Marketing::Denied unless actor && original.user_id == entry.user_id && original.fulfillment["pass_entry_id"] == entry.id
    if review.is_a?(Appointments::Completion) && review.order == original
      result = review.order.fulfillment.dig("termination", "result")
      return if original.status == "pending_completion" && result == "not_started"
      return if original.status == "completed" && original.fulfillment.dig("termination", "pass") == "return" && result == "partial"
    end
    return if review.is_a?(Appointments::PassReturnReview) && review.authorized?(original, entry, actor)

    raise Marketing::Denied
  end

  def complete!(entry:, app:)
    Marketing.run("plan", "complete", user: entry.user, app: app, number: entry.number, id: entry.id) do
      if (order = Order.appointments.lock.find_by(order_no: entry.number, user_id: entry.user_id))
        raise Marketing::Pending unless order.completed_at && order.status == "completed" && order.app_id == app.id &&
          order.fulfillment["pass_entry_id"] == entry.id && order.fulfillment.dig("termination", "pass") != "return"
      end
      row = PassEntry.lock.find(entry.id)
      raise Marketing::Denied unless row.kind == "use" && row.state == "confirmed" && row.user_id == entry.user_id
      if Memberships.enabled?
        PeizhenMemberships.completed!(buyer: row.user, app: app, number: "use.#{row.id}", kind: "redemption",
          paid_cents: 0, completed: true, redeemed: true)
      end
      { pass_entry: row, pass_card: row.pass_card, pass_purchase: row.pass_card.pass_purchase, result: { progress: Memberships.enabled? } }
    end
  end
end
