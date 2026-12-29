module Api
  module MiniProgram
    class PassOffersController < BaseController
      wrap_parameters false

      PAGE = AccountPagination::PAGE_SIZE
      MAX = AccountPagination::MAX_SAFE_INTEGER
      class InvalidInput < StandardError; end
      class InvalidArea < StandardError; end
      class Unavailable < StandardError; end

      def index = read_offers { list }
      def quote = read_offers { quote_for_buyer }

      private

      def read_offers
        return head :not_found unless Marketing.plans == PeizhenMarketing && Catalog.source == PeizhenCatalog && Catalog.policy == PeizhenCatalog

        action_name == "index" ? list_input! : quote_input!
        session = Patients::Session.new(app: @app, token: session_token)
        encoded = nil
        session.transaction do |buyer, identity|
          raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id
          PeizhenCheckout.verify!(buyer, identity.app)
          @buyer = buyer
          area = Area.opened.lock("FOR SHARE NOWAIT").find_by(id: @area_id) || raise(InvalidArea)
          Category.synchronize!(shared: true)
          @catalog = Directory::ServiceCatalog.new(area, cover_url: nil)
          @services = {}
          # Session owns a requires_new transaction. Keep the authorization
          # and sale locks for this read, then release without committing.
          encoded = ActiveSupport::JSON.encode(yield.merge(area_id: area.id))
          raise ActiveRecord::Rollback
        end
        raise Unavailable unless encoded
        render json: encoded
      rescue InvalidInput
        code = action_name == "index" ? "invalid_query" : "invalid_pass_quote"
        render_error(:bad_request, code, "请核对套餐和优惠选项")
      rescue InvalidArea
        render_error(:unprocessable_content, "area_unavailable", "地区未开放，请重新选择")
      rescue Patients::Denied
        with_current_user { head :not_found }
      rescue Unavailable, Catalog::Error, Marketing::Error, Points::Error, ActiveRecord::RecordNotFound,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, KeyError, TypeError, ArgumentError
        render_error(:conflict, "pass_offer_unavailable", "请重新核对套餐和优惠")
      end

      def list_input!
        query = request.query_parameters
        raise InvalidInput unless request.raw_post.to_s.empty? && request.request_parameters.empty? &&
          (query.keys - %w[area_id before_id]).empty? && request.query_string.split("&", -1).size == query.size
        @area_id = identifier!(query["area_id"])
        @before = identifier!(query["before_id"]) if query.key?("before_id")
      end

      def quote_input!
        @id = identifier!(request.path_parameters[:id])
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        values = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless values.is_a?(Hash) && (values.keys - %w[area_id version coupon_id use_points]).empty?
        @area_id, @version, @coupon_id, @use_points = values.values_at("area_id", "version", "coupon_id", "use_points")
        raise InvalidInput unless positive?(@area_id) && amount?(@version) && boolean?(@use_points) &&
          (!values.key?("coupon_id") || positive?(@coupon_id))
      rescue JSON::ParserError
        raise InvalidInput
      end

      def identifier!(value)
        id = Directory.id(value) if value.is_a?(String)
        raise InvalidInput unless positive?(id)
        id
      end

      def positive?(value) = value.is_a?(Integer) && value.between?(1, MAX)
      def amount?(value) = value.is_a?(Integer) && value.between?(0, MAX)
      def boolean?(value) = value == true || value == false
      def named?(value) = value.is_a?(String) && value.present?
      def plans = MarketingOffer.where(kind: "plan", enabled: true)

      # Only public rows can be pagination cursors. Read further batches when
      # the candidate page includes sold-out or unavailable plans.
      def list
        scope = @before ? plans.where("id < ?", @before) : plans
        rows = scope.find_each(order: :desc, batch_size: PAGE + 1).lazy.filter_map do |row|
          row.check_capacity!(@buyer)
          offer(row)
        rescue Unavailable, Catalog::Error, Marketing::Error
          nil
        end.take(PAGE + 1).to_a
        { items: rows.first(PAGE), next_before_id: (rows[PAGE - 1][:id] if rows.size > PAGE) }
      end

      def offer(row)
        if row.category_id
          tree = @plan_tree ||= Catalog.tree("plan")
          raise Unavailable unless tree.ancestors(row.category_id).all?(&:active?)
        end
        rules = row.terms
        raise Unavailable unless positive?(row.id) && amount?(row.lock_version) && named?(row.name) && rules.is_a?(Hash) &&
          !rules.keys.intersect?(%w[coupon_id discount offset points due]) &&
          positive?(rules["price"]) && positive?(rules["days"]) && rules["days"] <= 99_999 &&
          %w[gift redeem unequal reward_enabled].all? { |key| boolean?(rules.fetch(key, false)) }
        activation, limit = rules.values_at("activation", "activate_days")
        gift = rules.fetch("gift", false)
        raise Unavailable unless (activation == "purchase" && limit.nil? && !gift) ||
          (activation == "first" && (limit.nil? || (positive?(limit) && limit <= 99_999)))
        { id: row.id, version: row.lock_version, name: row.name, price_cents: rules["price"], activation: activation,
          days: rules["days"], activate_days: limit, gift: gift, groups: groups(rules) }
      end

      def groups(rules)
        groups = rules["groups"]
        raise Unavailable unless groups.is_a?(Hash) && groups.any? && groups.keys.all? { |key| named?(key) } && groups.values.all?(Hash)
        titles = groups.values.map { |g| g["title"] }
        references = groups.values.map { |g| g["reference_cents"] }
        raise Unavailable unless titles.all? { |name| named?(name) } && titles.uniq.size == titles.size &&
          ((!rules["unequal"] && references.compact.empty?) || references.all? { |value| positive?(value) })
        groups.values.map do |group|
          items, durations, minutes, units = group.values_at("items", "durations", "minutes", "units")
          raise Unavailable unless positive?(units) && items.is_a?(Array) && items.any? && items.uniq == items && items.all? { |id| named?(id) } &&
            durations.is_a?(Hash) && items.sort == durations.keys.sort && (minutes.nil? || positive?(minutes))
          services = items.map do |code|
            service = @services[code] ||= service_for_sale(code)
            raise Unavailable unless service[:duration_minutes].eql?(durations[code]) && (!minutes || minutes == service[:duration_minutes])
            service
          end
          { title: group["title"], units: units, duration_minutes: minutes, services: services }
        end
      end

      def service_for_sale(code)
        row = Service.for_sale.lock("FOR SHARE NOWAIT").find_by(code: code)
        raise Unavailable unless row && positive?(row.id) && named?(row.name) && positive?(row.price) &&
          positive?(row.duration) && @catalog.available?(row.id)
        row.bookable!
        { id: row.id, name: row.name, duration_minutes: row.duration, price_cents: row.price }
      end

      def quote_for_buyer
        row = plans.lock("FOR SHARE NOWAIT").find_by(id: @id, lock_version: @version) || raise(Unavailable)
        public_offer = offer(row)
        coupon = buyer_coupon if @coupon_id
        price = Marketing::Passes.price(offer: row, user: @buyer, coupon: coupon, use_points: @use_points)
        raise Unavailable unless price.is_a?(Hash) && price["price"] == public_offer[:price_cents] &&
          price["version"] == @version && price["coupon_id"] == @coupon_id
        discount = price.fetch("discount", 0)
        points, offset = price.fetch("points", 0), price.fetch("offset", 0)
        due = price["due"]
        raise Unavailable unless [ discount, points, offset, due ].all? { |value| amount?(value) } &&
          (@coupon_id ? discount.positive? : discount.zero?) && points.zero? == offset.zero? &&
          (points.zero? || (@use_points && Points.enabled? && row.terms["redeem"] && (!coupon || coupon.snapshot["points"]))) &&
          due + discount + offset == public_offer[:price_cents]
        { offer: public_offer, coupon_id: @coupon_id, discount_cents: discount, points: points, offset_cents: offset, due_cents: due }
      end

      def buyer_coupon
        raise Unavailable unless Marketing.coupons == PeizhenMarketing
        coupon = Coupon.where(user_id: @buyer.id).with_status("available").lock("FOR SHARE NOWAIT").find_by(id: @coupon_id)
        rules = coupon&.snapshot
        raise Unavailable unless rules.is_a?(Hash) && rules["scope"] == "plans" && rules["plans"].is_a?(Array) &&
          rules["plans"].all? { |id| positive?(id) } && rules["plans"].include?(@id) &&
          positive?(rules["discount"]) && amount?(rules["minimum"]) && boolean?(rules["points"])
        coupon
      end
    end
  end
end
