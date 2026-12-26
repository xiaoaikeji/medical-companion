# Publisher-side estimates only. No forecast writes income, points or cash.
class PeizhenForecast
  class Review < StandardError
    attr_reader :rows, :token, :reason_error

    def initialize(rows, token, reason_error: nil)
      @reason_error = reason_error
      @rows, @token = rows, token
      super("请核对收益预览和补贴金额")
    end
  end

  def self.check!(subject, actor, confirmation, preview: false, reason: nil, basis: nil)
    raise Review.new([], nil) if preview && Catalog.source != PeizhenCatalog
    return unless Catalog.source == PeizhenCatalog

    options = Setting.where(key: %w[operations commission]).pluck(:key, :settings).to_h
    forecast = options.dig("operations", "forecast") || {}
    return if !preview && !forecast.key?("reserve_cents")

    rows = new(options).estimate(subject)
    risks = rows.select { |row| row[:gap].to_i.positive? }
    if risks.any?
      token = Digest::SHA256.hexdigest([ actor.id, rows ].to_json)
      token = Rails.application.message_verifier("commission-estimate").generate(Digest::SHA256.hexdigest([ token, basis ].to_json)) if basis
    end
    raise Review.new(rows, token) if preview || (token && token != confirmation)
    return unless token

    unless reason.is_a?(String) && reason.strip.size.between?(1, 300)
      raise Review.new(rows, token, reason_error: "请填写补贴原因，最多 300 字")
    end
    { accepted_at: Time.current.iso8601(6), admin_id: actor.id, estimates: risks, reason: reason.strip }
  end

  def initialize(options)
    @forecast = options.dig("operations", "forecast") || {}
    @policy = options["commission"] || {}
    @points = Points::Settings.current.effective if Points.enabled?
    @membership = Memberships::Rules.current if Memberships.enabled?
    @coupons = Marketing.coupons ? coupon_terms : []
    @plans = Marketing.plans ? MarketingOffer.where(kind: "plan", enabled: true).order(:id).to_a : []
    @tree = Catalog.tree("service")
  end

  def estimate(subject)
    services = Service.supplying.order(:id).to_a
    @by_code = services.index_by(&:code)
    plans = @plans
    if subject.is_a?(Service)
      services = [ subject ]
      @by_code[subject.code] = subject
      plans = plans.select { |offer| offer.terms["groups"].values.any? { |g| g["items"].include?(subject.code) } }
    elsif subject.is_a?(MarketingOffer) && subject.kind == "plan"
      services = []
      plans = [ subject ]
    elsif subject.is_a?(MarketingOffer)
      services = services.select { |s| applies?(subject.terms, s) }
      plans = plans.select { |plan| Array(subject.terms["plans"]).include?(plan.id) }
    end
    rows = services.flat_map { |s| single(s) } + plans.map { |plan| package(plan) }
    if subject.is_a?(Service) || (subject.is_a?(Setting) && subject.key == "commission")
      rows.concat(services.filter_map { |service| overtime(service) })
      if subject.is_a?(Setting) || subject.persisted?
        rows.concat(outstanding(subject.is_a?(Service) ? subject : nil))
      end
    end
    rows
  end

  private

  # Current campaigns govern new claims. Issued coupons keep their original item codes.
  def coupon_terms
    now = Time.current
    offers = MarketingOffer.where(kind: "coupon", enabled: true)
    counts = Coupon.where(marketing_offer_id: offers.where.not(stock: nil).select(:id), replacement_for_id: nil)
      .group(:marketing_offer_id).count
    current = offers.filter_map do |offer|
      next if offer.stock && counts.fetch(offer.id, 0) >= offer.stock

      terms = offer.terms
      next if %w[claim_until end].any? { |key| terms[key] && Time.iso8601(terms[key]) <= now }

      terms
    end
    issued = Coupon.with_status("available", now).distinct.pluck(:snapshot)
    (current + issued).uniq
  end

  def applies?(terms, service)
    return terms["items"].include?(service.code) if terms["items"]

    case terms["scope"]
    when "all" then true
    when "category" then @tree.ancestors(service.category_id).map(&:id).include?(terms["category_id"])
    else false
    end
  end

  def single(service)
    price = service.price
    points = @points&.merge(service.rules.fetch("points", {}))
    reductions = [ 0 ]
    @membership&.levels&.each do |level|
      reductions << @membership.benefit(level["code"], service.code, price) if level["enabled"]
    end
    coupons = @coupons.select { |terms| applies?(terms, service) }
    floor = lowest(price, reductions.max, points, coupons)
    fee = commission(service)
    rows = [ result("#{service.name} · 原价", price, fee), result("#{service.name} · 优惠用满", floor, fee) ]
    if fee && (travel = @forecast["travel_cents"])
      rows.first[:income] = fee - travel
      if service.duration && (minutes = @forecast["travel_minutes"])
        hourly = Rational((fee - travel) * 60, service.duration + minutes).round
        rows.first[:hourly] = hourly
        rows.first[:low] = hourly < @forecast["hourly_cents"] if @forecast["hourly_cents"]
      end
    end
    rows
  end

  # The base visit's per-order cost and target do not price another payment.
  def overtime(service)
    terms = service.rules["overtime"]
    return unless terms

    paid = terms.fetch("unit_cents")
    rate = PeizhenMarketing.commission(service, @policy)["overtime_bps"]
    fee = Rational(paid * rate, 10_000).round if rate
    { label: "#{service.name} · 加时 #{terms.fetch('unit_minutes')} 分钟（未计手续费）",
      paid: paid, fee: fee, difference: (paid - fee if fee) }
  end

  # A sold card is an obligation, not a new sale. Never charge its coupon again.
  def outstanding(service)
    units = 0
    fees = 0
    # Across the platform, a shared redemption group is one obligation,
    # even if it allows multiple different services.
    cards = PassCard.includes(:pass_entries, :pass_purchase)
    cards = cards.where(pass_purchase: service.related_purchases) if service
    cards.find_each do |card|
      next if card.status.in?(%w[expired refunded exhausted])

      left = card.remaining
      card.groups.each do |key, group|
        next if service && !group["items"].include?(service.code)
        count = left.fetch(key) + card.pass_entries.select { |e| e.bucket == key && e.state == "held" }.sum(&:units)
        next if count.zero?
        costs = group["items"].map { |code| commission(@by_code[code]) }
        units += count
        fees = fees + costs.max * count if fees && costs.all?
        fees = nil unless costs.all?
      end
    end
    return [] if units.zero?

    total = fees + @forecast["cost_cents"] * units if fees && @forecast["cost_cents"]
    [ { label: "已售卡待履约 · #{units} 次", fee: fees, obligation: total } ]
  end

  def package(offer)
    terms = offer.terms
    coupons = @coupons.select { |coupon| Array(coupon["plans"]).include?(offer.id) }
    points = @points.merge("redeem" => true) if @points && terms["redeem"]
    floor = lowest(terms["price"], 0, points, coupons)
    groups = terms["groups"].values
    costs = groups.map do |group|
      fees = group["items"].map { |code| commission(@by_code[code]) }
      fees.max * group["units"] if fees.all?
    end
    result("#{offer.name} · 全部用完", floor, (costs.sum if costs.all?), groups.sum { |g| g["units"] })
  end

  def lowest(price, reduction, points, offers)
    paths = [ [ price - reduction, true ] ]
    offers.each do |coupon|
      next if price < coupon["minimum"]
      paths << [ [ price - coupon["discount"], 0 ].max, coupon["points"] ]
    end
    paths.map do |due, allowed|
      if points && allowed
        available = (due * points.fetch("per_yuan") + 99) / 100
        due -= PeizhenMarketing.convert(points, due, available).last
      end
      due
    end.min
  end

  def commission(service)
    return unless service
    terms = PeizhenMarketing.commission(service, @policy)
    return terms["fixed_cents"] if terms["mode"] == "fixed"
    rate = terms["rate_bps"]
    Rational(service.price * rate, 10_000).round if rate
  end

  def result(label, paid, fee, units = 1)
    row = { label: label, paid: paid, fee: fee }
    return row unless fee

    row[:difference] = paid - fee
    return row unless @forecast["cost_cents"]

    row[:remaining] = row[:difference] - units * @forecast["cost_cents"]
    row[:subsidy] = [ -row[:remaining], 0 ].max
    if @forecast["reserve_cents"]
      row[:gap] = [ units * @forecast["reserve_cents"] - row[:remaining], 0 ].max
    end
    row
  end
end
