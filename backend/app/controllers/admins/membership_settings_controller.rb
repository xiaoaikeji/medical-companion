module Admins
  class MembershipSettingsController < BaseController
    before_action :authorize_configuration
    rescue_from Memberships::Denied, with: -> { head :forbidden }

    def show
      @rules = Memberships::Rules.current
      @items = @rules.levels
    end

    def update
      input = params.require(:membership)
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters)

      @rules = Memberships::Rules.current
      @reason = input[:reason]
      @basis = input[:basis]
      @mode = input[:mode]
      @items = @rules.levels
      rows = input.require(:levels)
      raise ActionController::BadRequest unless rows.is_a?(ActionController::Parameters)

      raise ActionController::BadRequest unless [ @basis, @mode, @reason ].all? { |value| value.is_a?(String) }
      @items = rows.values.map do |row|
        raise ActionController::BadRequest unless row.is_a?(ActionController::Parameters)
        raise ActionController::BadRequest unless row.values.all? { |value| value.is_a?(String) }
        row.permit(:code, :name, :rank, :enabled, :auto, :count, :amount, :price, :plan, :minimum, :discount,
          :description, :services, :exceptions).to_h
      end
      levels = @items.filter_map { |row| parse_level(row) }
      Memberships::Rules.publish!(actor: current_admin, version: integer(input[:version]), basis: @basis, mode: @mode,
        levels: levels, reason: @reason)
      redirect_to admins_membership_settings_path, notice: "已保存#{Memberships.label}设置", status: :see_other
    rescue Memberships::Denied
      raise
    rescue Memberships::Conflict
      redirect_to admins_membership_settings_path, alert: "配置已变化，请核对最新版本后重试", status: :see_other
    rescue Memberships::Error, ActiveRecord::ActiveRecordError => error
      flash.now[:alert] = error.is_a?(Memberships::Error) ? error.message : "保存失败，原设置未更改"
      if @invalid_field
        @field_error = flash.now[:alert]
        flash.now[:alert] = "#{@invalid_field.first['name'].presence || '新增等级'} · #{@field_error}"
      end
      render :show, status: :unprocessable_content
    end

    private

    def authorize_configuration
      return head :not_found unless Memberships.enabled?

      head :forbidden unless Memberships.allowed?(current_admin, user_access, :configure)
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

    def parse_level(row)
      return if row.except("auto", "enabled").values.all?(&:blank?)

      code = row["code"].presence
      @rules.level(code) if code
      raise Memberships::Error, "请填写等级顺序" unless row["rank"].present?

      item = { "code" => code || SecureRandom.uuid, "name" => row["name"].to_s.strip,
        "enabled" => row["enabled"] == "1", "auto" => row["auto"] == "1", "plan" => row["plan"].presence,
        "description" => row["description"].to_s.strip, "services" => row["services"].to_s.split(/[、,，\s]+/).uniq }
      %w[rank count amount minimum discount price].each do |key|
        @invalid_field = [ row, key ]
        item[key] = key.in?(%w[rank count]) ? integer(row[key]) : cents(row[key])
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
