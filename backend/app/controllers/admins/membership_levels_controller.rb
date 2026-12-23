module Admins
  class MembershipLevelsController < BaseController
    include MembershipConfiguration

    STATUSES = { "enabled" => "启用", "disabled" => "停用" }.freeze
    FIELDS = %i[version reason name rank enabled auto count amount paid price retained_count retained_amount retained_price minimum discount services description exceptions].freeze

    before_action :list_context
    before_action :load_catalog, only: %i[new edit create update]
    rescue_from Catalog::Denied, with: -> { head :forbidden }
    rescue_from Catalog::Error, with: ->(error) { render plain: error.message, status: :unprocessable_content }
    before_action :find_level, only: %i[edit update status]
    rescue_from Memberships::Conflict, with: :stale

    def index
      rows = @rules.levels
      rows = rows.select { |item| item["enabled"] == (@status == "enabled") } if @status
      rows = rows.select { |item| item["name"].downcase.include?(@query.downcase) } if @query.present?
      page = [ @context.fetch(:page, 1).to_i, [ (rows.size + 19) / 20, 1 ].max ].min
      @pagy = Pagy::Offset.new(count: rows.size, page: page, limit: 20)
      @items = rows.slice(@pagy.offset, @pagy.limit)
    end

    def new
      @item = { "enabled" => true, "auto" => true }
      render :form
    end

    def edit
      @item = @original.merge("paid" => @original["plan"].present?, "price" => @original["price"] || @original["inactive_price"])
      render :form
    end

    def create
      save_level
    end

    def update
      save_level
    end

    def status
      input = params.expect(level: %i[version reason enabled])
      enabled = input[:enabled]
      raise ActionController::BadRequest unless enabled.in?(%w[0 1])
      raise Memberships::Conflict if @original["enabled"] == (enabled == "1")

      persist(@original.merge("enabled" => enabled == "1"), input, enabled == "1" ? "启用" : "停用")
    rescue PeizhenForecast::Review => error
      @forecast = error
      @pending_level = @original
      index
      render :index, status: :unprocessable_content
    rescue Memberships::Denied, Memberships::Conflict
      raise
    rescue Memberships::Error, ActiveRecord::ActiveRecordError => error
      redirect_to admins_membership_levels_path(@context), alert: error_message(error), status: :see_other
    end

    private

    def load_catalog
      @catalog = Catalog.options(admin: current_admin) if Catalog.source
      if !@catalog && params[:level].is_a?(ActionController::Parameters) && params[:level].key?(:coverage)
        raise Catalog::Error, "目录已关闭，请刷新核对，旧范围未修改"
      end
    end

    def list_context
      @query = params[:q].to_s.strip.first(100) if params[:q].is_a?(String)
      @status = params[:status].presence_in(STATUSES.keys)
      @filters = { q: @query.presence, status: @status }.compact
      @context = @filters.merge(list_page_params)
    end

    def find_level
      @original = @rules.levels.find { |item| item["list_id"].to_s == params[:id] }
      head :not_found unless @original
    end

    def save_level
      input = params.expect(level: FIELDS)
      raise ActionController::BadRequest unless input.values.all? { |value| value.is_a?(String) }
      raise ActionController::BadRequest unless input[:auto].in?(%w[0 1])
      # Forms opened before the switch was added do not post the current status.
      input[:enabled] ||= @original["enabled"] ? "1" : "0" if @original
      input[:paid] ||= (@original&.dig("plan") || input[:price].present?) ? "1" : "0"
      raise ActionController::BadRequest unless input[:enabled].in?(%w[0 1]) && input[:paid].in?(%w[0 1])

      @item = input.except(:version, :reason).to_h
      %w[count amount price].each do |key|
        next if @item[key == "price" ? "paid" : "auto"] == "1"

        @item[key] = retained_value(key, @item)
      end
      if @catalog
        @item["coverage"] = params[:level][:coverage]
        @item["services"] = params.permit(chosen: [])[:chosen] || []
        if @item["coverage"] == "all"
          @item["inactive_services"] = Array(params.permit(retained_services: [])[:retained_services]) & @catalog.items.keys
        end
        @item["overrides"] = {}
        @item["exceptions"] = ""
        parse_selection(@item)
      elsif @original && (!input.key?(:services) || !input.key?(:exceptions))
        raise Memberships::Error, "缺少旧范围，请刷新核对"
      end
      row = parse_level(@item)
      persist(row, input, @original ? "编辑" : "新增")
    rescue PeizhenForecast::Review => error
      @forecast = error
      render :form, status: :unprocessable_content
    rescue Memberships::Denied, Memberships::Conflict
      raise
    rescue Memberships::Error, ActiveRecord::ActiveRecordError => error
      flash.now[:alert] = error_message(error)
      @field_error = flash.now[:alert] if @invalid_field
      render :form, status: :unprocessable_content
    end

    def persist(row, input, action)
      levels = @rules.levels.map { |level| level == @original ? row : level }
      levels << row unless @original
      change = { "operation" => action, "title" => row["name"], "identifier" => row["code"] }
      publish_configuration(input, levels: levels, change: change)
      redirect_to admins_membership_levels_path(@context), notice: "已#{action}#{row['name']}", status: :see_other
    end

    def stale
      redirect_to admins_membership_levels_path(@context), alert: "会员规则已更新，请核对后再操作", status: :see_other
    end

    def error_message(error)
      error.is_a?(Memberships::Error) ? error.message : "保存失败，原设置未更改"
    end

    def integer(value)
      return if value.blank?
      raise Memberships::Error, "请填写非负整数" unless value.is_a?(String) && value.match?(/\A\d{1,10}\z/)

      value.to_i
    end

    def cents(value)
      return if value.blank?
      unless value.is_a?(String) && value.match?(/\A\d{1,8}(?:\.\d{1,2})?\z/)
        raise Memberships::Error, "请用元填写金额，最多两位小数"
      end

      (value.to_d * 100).to_i
    end

    def parse_selection(row)
      @invalid_field = nil
      choices = params[:exceptions]
      choices = ActionController::Parameters.new if choices.nil? && @catalog.items.empty?
      unless choices.is_a?(ActionController::Parameters) && choices.keys.sort == @catalog.items.keys.sort
        raise Memberships::Error, "目录已变化或选项不完整，请刷新核对"
      end
      choices.each_pair do |id, input|
        raise Memberships::Error, "项目例外无效" unless input.is_a?(ActionController::Parameters)
        case input[:mode]
        when "inherit" then next
        when "off" then row["overrides"][id] = "off"
        when "custom"
          row["overrides"][id] = { "minimum" => cents(input[:minimum]), "discount" => cents(input[:discount]) }
          raise Memberships::Error, "请填写项目优惠门槛和减免" if row["overrides"][id].values.any?(&:nil?)
        else raise Memberships::Error, "请选择项目例外"
        end
      end
      case row["coverage"]
      when "all"
        raise Memberships::Error, "全部适用时请取消勾选具体项目" if row["services"].any?
      when "selected"
        raise Memberships::Error, "请勾选适用项目" if row["services"].empty?
      else raise Memberships::Error, "请选择适用范围"
      end
    end

    def retained_value(key, input)
      previous = @original&.dig(key) || @original&.dig("inactive_#{key}")
      value = input["retained_#{key}"]
      return previous if value.nil?
      return if value.blank?

      number = key == "count" ? integer(value) : cents(value)
      key == "price" && !number.positive? ? previous : number
    rescue Memberships::Error
      previous
    end

    def assign_purchase(item, row)
      # The active plan is part of purchase quotes. Keep its identity when sales are turned off.
      plan = @original&.dig("plan") || @original&.dig("inactive_plan")
      if row["paid"] == "1"
        @invalid_field = [ row, "price" ]
        item["price"] = cents(row["price"])
        raise Memberships::Error, "购买价格须大于 0 元" unless item["price"]&.positive?

        item["plan"] = plan || SecureRandom.uuid
      else
        item["inactive_plan"] = plan if plan
        item["inactive_price"] = row["price"]
      end
    end

    def parse_level(row)
      code = @original&.fetch("code")
      @invalid_field = [ row, "name" ]
      raise Memberships::Error, "请填写等级名称" if row["name"].blank?

      @invalid_field = [ row, "rank" ]
      raise Memberships::Error, "请填写等级顺序" if row["rank"].blank?

      item = { "code" => code || SecureRandom.uuid, "name" => row["name"].to_s.strip,
        "enabled" => row["enabled"] == "1", "auto" => row["auto"] == "1",
        "description" => row["description"].to_s.strip, "services" => row["services"].to_s.split(/[、,，\s]+/).uniq }
      assign_purchase(item, row)
      %w[rank count amount minimum discount].each do |key|
        if !item["auto"] && key.in?(%w[count amount])
          item[key] = row[key]
          next
        end
        @invalid_field = [ row, key ]
        item[key] = key.in?(%w[rank count]) ? integer(row[key]) : cents(row[key])
      end
      if item["enabled"] && item["auto"] && !item[@rules.basis]&.positive?
        @invalid_field = [ row, @rules.basis ]
        raise Memberships::Error, @rules.basis == "count" ? "次数门槛须大于 0 次" : "消费门槛须大于 0 元"
      end
      @invalid_field = nil
      if item["minimum"] || item["discount"]
        %w[minimum discount].each do |key|
          next if item[key]&.positive?

          @invalid_field = [ row, key ]
          raise Memberships::Error, key == "minimum" ? "优惠门槛须大于 0 元" : "减免金额须大于 0 元"
        end
        if item["discount"] > item["minimum"]
          @invalid_field = [ row, "discount" ]
          raise Memberships::Error, "减免金额不能超过优惠门槛"
        end
      end
      if !code && !item["discount"] && !item["minimum"] && Memberships.policy.respond_to?(:default_discount)
        item.merge!(Memberships.policy.default_discount)
      end
      @invalid_field = [ row, "services" ]
      if @catalog
        item["services"] = row["services"].uniq
        item["inactive_services"] = row["inactive_services"] if row["inactive_services"].present?
        item["overrides"] = row["overrides"]
        @invalid_field = nil
        return item.compact
      end
      item["services"].each { |id| Memberships.number!(id) }
      item["overrides"] = {}
      @invalid_field = [ row, "exceptions" ]
      row["exceptions"].to_s.lines.map(&:strip).compact_blank.each do |line|
        id, floor, discount, extra = line.split
        if extra || item["overrides"].key?(id) || (floor == "关闭" ? discount : !discount)
          raise Memberships::Error, "项目例外须逐行填写，每个项目只填一次"
        end
        if floor == "关闭"
          item["overrides"][id] = "off"
        else
          minimum, reduction = cents(floor), cents(discount)
          unless minimum.positive? && reduction.between?(1, minimum)
            raise Memberships::Error, "项目 #{id} 的减免须大于 0 元，且不能超过优惠门槛"
          end
          item["overrides"][id] = { "minimum" => minimum, "discount" => reduction }
        end
      end
      @invalid_field = nil
      item.compact
    end
  end
end
