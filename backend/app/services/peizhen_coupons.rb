module PeizhenCoupons
  CHANNELS = { "admin" => "后台发放", "claim" => "用户领取", "newcomer" => "新人注册" }.freeze

  module_function

  def reissue_days
    Setting.find_by(key: "marketing")&.settings&.fetch("reissue_days", 7) || 7
  end

  # Share the coupon tab's authorization, version check and transaction.
  def save_reissue_days(before, after, days)
    Setting.insert_all([ { key: "marketing" } ], unique_by: :key)
    row = Setting.lock.find_by!(key: "marketing")
    previous = row.settings.fetch("reissue_days", 7)
    row.update!(settings: row.settings.merge("reissue_days" => days))
    [ before.merge("reissue_days" => previous), after.merge("reissue_days" => days) ]
  end

  def inactive_period(input, offer)
    prior = offer.persisted? ? Marketing::Configuration.edit_fields(offer) : {}
    keys = input["period"] == "fixed" ? %w[days] : %w[start finish]
    keys.each_with_object({}) do |key, values|
      field = "retained_#{key}"
      previous = prior[key] || prior[field]
      draft = input[field].presence
      if draft
        values[key] = key == "days" ? Marketing::Configuration.duration(draft) : Date.iso8601(draft).iso8601
      elsif previous
        values[key] = previous
      end
    rescue Marketing::Error, Date::Error, TypeError
      values[key] = previous if previous
    end
  end

  def terms(input, terms)
    choices = input.fetch("channels", %w[admin claim])
    raise Marketing::Error, "请至少选择一种发放方式" unless choices.is_a?(Array) && choices.any? && (choices - CHANNELS.keys).empty?
    first = Date.iso8601(input["claim_start"]).in_time_zone if input["claim_start"].present?
    last = Date.iso8601(input["claim_finish"]).in_time_zone.tomorrow if input["claim_finish"].present?
    raise Marketing::Error, "请核对领券时间" if first && last && first >= last
    raise Marketing::Error, "领券开始日不能晚于优惠券有效期" if first && terms["end"] && first >= Time.iso8601(terms["end"])
    terms.merge("channels" => choices.uniq, "claim_from" => first&.iso8601, "claim_until" => last&.iso8601).compact
  rescue Date::Error
    raise Marketing::Error, "领券日期无效"
  end

  def check!(terms, source, now)
    raise Marketing::Denied unless terms.fetch("channels", %w[admin claim]).include?(source)
    raise Marketing::Error, "领取尚未开始" if terms["claim_from"] && Time.iso8601(terms["claim_from"]) > now
    raise Marketing::Error, "领取已结束" if terms["claim_until"] && Time.iso8601(terms["claim_until"]) <= now
  end

  # Runs only for a newly created account, never for a second app binding.
  def welcome(user, app)
    return unless Marketing.coupons == PeizhenMarketing
    MarketingOffer.where(kind: "coupon", enabled: true).where("terms -> 'channels' @> ?", [ "newcomer" ].to_json).find_each do |offer|
      Marketing::Coupons.issue!(offer: offer, user: user, source: "newcomer", app: app, number: "welcome.#{offer.id}.#{user.id}")
    rescue Marketing::Error, Catalog::Error => error
      Rails.logger.info("新人券未发放  活动 #{offer.id}  #{error.class.name}")
    end
  end
end
