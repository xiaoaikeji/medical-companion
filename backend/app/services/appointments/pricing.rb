module Appointments
  # Quotes bind a buyer's selection to one request (or one revision of the
  # agreed arrangement). The ticket contains no patient data or contact fields.
  class Pricing
    class Changed < Marketing::Error; end
    Quote = Data.define(:terms, :ticket)
    Selection = Data.define(:choice, :coupon_id, :use_points, :card_id, :bucket) do
      def card? = choice == "card"
    end

    def self.lock_rules!
      Category.synchronize!(shared: true)
      Setting.where(key: %w[booking commission membership points]).order(:key).lock("FOR SHARE").load
    end

    def self.select(choice: "none", coupon_id: nil, use_points: false, card_id: nil, bucket: nil)
      valid = case choice
      when "none", "member" then coupon_id.nil? && card_id.nil? && bucket.nil?
      when "coupon" then coupon_id.is_a?(Integer) && Directory.id(coupon_id) && card_id.nil? && bucket.nil?
      when "card"
        card_id.is_a?(Integer) && Directory.id(card_id) && bucket.is_a?(String) && bucket.present? && !use_points && coupon_id.nil?
      end
      unless valid && [ true, false ].include?(use_points)
        raise Changed, "请选择单次付费的一种优惠，或单独使用次卡"
      end
      Selection.new(choice, coupon_id, use_points, card_id, bucket)
    end

    def self.decode(ticket, buyer, context)
      data = verifier.verified(ticket) if ticket.is_a?(String)
      unless data && data[0] == buyer.id && data[1] == context
        raise Changed, "请重新核对下单账号、预约内容和金额"
      end
      Selection.new(*data.fetch(2))
    end

    def self.verifier = Rails.application.message_verifier("appointment-price-v1")

    def initialize(user, service, price, at, context, worker: nil)
      @worker = worker
      @user, @service, @price, @at, @context = user, service, price, at, context
    end

    # Keep pass redemption independent of the cash comparison. An unavailable
    # choice can explain its failure but can never carry a confirmation ticket.
    def options
      choices = []
      unless @service.rules["sale_closed"]
        choices << { choice: "none" }
        choices << { choice: "member" } if Memberships.enabled?
        if Marketing.coupons
          Coupon.where(user: @user).with_status("available").order(:expires_at, :id).each do |coupon|
            choices << { choice: "coupon", coupon_id: coupon.id }
          end
        end
      end
      cash = choices.flat_map do |choice|
        options = [ option(**choice) ]
        options << option(**choice, use_points: true) if Points.enabled? && options.first.ticket
        options
      end
      cards = []
      if Marketing.plans
        PassCard.where(holder: @user, pass_purchase: @service.related_purchases)
          .order(Arel.sql("COALESCE(expires_at, activate_by) ASC NULLS LAST"), :id).each do |card|
          card.groups.each do |key, group|
            next unless group.fetch("items").include?(@service.code)
            cards << option(choice: "card", card_id: card.id, bucket: key)
          end
        end
      end
      { cash: cash.sort_by { |q| [ q.terms.fetch("payable", Float::INFINITY), q.terms["points"].to_i ] }, cards: cards }
    end

    def quote(selection, expected: nil)
      terms = selection.card? ? pass(selection) : single(selection)
      terms["price"] = @price
      terms["item"] = @service.code
      terms["service_version"] = @service.lock_version
      terms["payment_minutes"] = Directory.payment_minutes if terms.fetch("payable").positive?
      terms = terms.as_json
      fingerprint = Digest::SHA256.hexdigest([ terms, @worker&.user_id ].to_json)
      identity = [ @user.id, @context, selection.to_h.values, fingerprint ]
      if expected && self.class.verifier.verified(expected) != identity
        raise Changed, "项目、人员、可用权益或金额已变化，请重新试算并确认"
      end
      terms["worker_user_id"] = @worker.user_id if expected && @worker
      unless expected
        terms = terms.except("commission", "allocations", "point_version", "point_rules")
      end
      Quote.new(terms, expected || self.class.verifier.generate(identity))
    end

    private

    def option(**choice)
      quote(self.class.select(**choice))
    rescue Changed => error
      Quote.new(choice.stringify_keys.merge("error" => error.message), nil)
    end

    def single(selection)
      coupon = Coupon.where(user: @user).lock.find(selection.coupon_id) if selection.coupon_id
      result = PeizhenCheckout.appointment_price(user: @user, service: @service, price: @price,
        coupon: coupon, use_points: selection.use_points, choice: selection.choice)
      raise Changed, result["error"] if result["error"]
      raise Changed, result["note"] if selection.choice == "member" && result["discount"].zero?
      if selection.use_points && result["points"].zero?
        raise Changed, result["note"] || "当前没有可抵扣的积分，请重新选择"
      end
      if coupon
        result["coupon_name"] = coupon.snapshot["name"]
        result["coupon_expires_at"] = coupon.expires_at.iso8601(6)
      end
      if result["points"].positive?
        result["allocations"] = Points::Book.read(@user).allocate(result.fetch("points"))
      end
      result
    rescue ActiveRecord::RecordNotFound
      raise Changed, "所选优惠券不可用，请重新选择"
    end

    def pass(selection)
      raise Changed, "用卡需先确定服务开始时间" unless @at
      card = PassCard.where(holder: @user).lock.find(selection.card_id)
      if card.pass_purchase.state != "paid" || card.pass_entries.exists?(kind: "refund", state: "held")
        raise Changed, "次卡正在售后或不可用"
      end
      error = Marketing::Passes.preview(card: card, user: @user, bucket: selection.bucket, item: @service.code, at: @at)
      raise Changed, error if error
      { "choice" => "card", "card_id" => card.id, "bucket" => selection.bucket, "units" => 1,
        "name" => card.pass_purchase.snapshot.fetch("name"), "group" => card.groups.fetch(selection.bucket).fetch("title"),
        "remaining" => card.remaining.fetch(selection.bucket), "activated" => card.activated_at.present?,
        "expires_at" => (card.expires_at || card.activate_by)&.iso8601(6),
        "commission" => PeizhenMarketing.commission(@service, Setting.find_by(key: "commission")&.settings || {}),
        "discount" => 0, "offset" => 0, "points" => 0, "payable" => 0 }
    rescue ActiveRecord::RecordNotFound
      raise Changed, "所选次卡不可用，请重新选择"
    end
  end
end
