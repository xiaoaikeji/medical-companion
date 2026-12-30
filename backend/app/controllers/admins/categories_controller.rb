module Admins
  class CategoriesController < BaseController
    before_action :load_scope
    rescue_from Catalog::Denied, with: -> { head :forbidden }

    def index
      @tree = Catalog.tree(@kind, admin: current_admin)
      rows = @tree.rows
      rows = rows.select { |row| row.state == @filters[:state] } if @filters[:state]
      rows = rows.select { |row| @tree.path(row.id).include?(@filters[:q]) } if @filters[:q]
      @pagy = Pagy::Offset.new(count: rows.size, page: [ list_page_params[:page].to_i.clamp(1, 999_999_999), [ (rows.size + 19) / 20, 1 ].max ].min, limit: 20)
      @items = rows.slice(@pagy.offset, @pagy.limit)
    end

    def new
      @category = Category.new(kind: @kind)
      render :form
    end

    def edit
      render :form
    end

    def image
      raise ActiveRecord::RecordNotFound unless @category.image.attached?

      send_data @category.image.download, type: @category.image.content_type, disposition: "inline"
    rescue ActiveStorage::FileNotFoundError
      head :not_found
    end

    def create
      @category = Category.new(kind: @kind)
      save
    end

    def update
      save
    end

    def status
      save
    end

    private

    def load_scope
      return head :not_found unless Catalog.policy

      @kinds = Catalog.kinds.select { |kind, _| Catalog.access(current_admin, kind, user_access).include?(:read) }
      @category = Category.find(params[:id]) if params[:id]
      @kind = @category&.kind || params[:kind].presence || @kinds.keys.first
      return head :forbidden unless @kinds.key?(@kind)
      @manage = Catalog.access(current_admin, @kind, user_access).include?(:manage)
      return head :forbidden unless @manage || action_name.in?(%w[index image])

      @filters = { kind: @kind, state: params[:state].presence_in(Category::STATES.keys), q: user_list_query&.first(80) }.compact
      @context = @filters.merge(list_page_params)
      @parents = parent_options unless action_name.in?(%w[index image status])
    end

    def parent_options
      tree = Catalog.tree(@kind, admin: current_admin)
      return tree.options unless @category

      excluded = tree.descendants(@category.id).to_set(&:id) << @category.id
      tree.options.reject { |_, id| excluded.include?(id) }
    end

    def save
      input = if action_name == "status"
        params.expect(category: %i[state lock_version archive_reason])
      else
        params.expect(category: %i[name parent_id description note position sort_order state lock_version archive_reason reason image remove_image])
      end
      if input[:image].present?
        MediaUpload.attach(input[:image], as: :icon) { |blob| persist(input, blob) }
      else
        persist(input)
      end
      redirect_to admins_categories_path(@context), notice: "分类已保存", status: :see_other
    rescue MediaUpload::Invalid, MediaUpload::Failed, Catalog::Error, BusinessReferences::LookupError => e
      raise if e.is_a?(Catalog::Denied)

      failure(e.message)
    rescue ActiveRecord::RecordInvalid
      failure(@category.errors.full_messages.join("，"))
    rescue ActiveRecord::ActiveRecordError
      failure("保存失败或版本已变化，请刷新核对")
    end

    def failure(message)
      return redirect_to admins_categories_path(@context), alert: message, status: :see_other if action_name == "status"

      @category.attachment_changes.delete("image")
      @category.association(:image_attachment).reset
      @category.association(:image_blob).reset
      flash.now[:alert] = message
      render :form, status: :unprocessable_content
    end

    def persist(input, blob = nil)
      Category.transaction do
        actor = Admin.lock.find(current_admin.id)
        Catalog.policy.lock_grant(actor) if Catalog.policy.respond_to?(:lock_grant)
        raise Catalog::Denied unless (%i[read manage] - Catalog.access(actor, @kind)).empty?

        Category.synchronize!
        @category.lock! if @category.persisted?
        raise Catalog::Error, "分类已变化，请刷新核对" unless input[:lock_version] == @category.lock_version.to_s
        raise Catalog::Error, "上级编号无效" if input[:parent_id].present? && !input[:parent_id].to_s.match?(/\A[1-9]\d{0,17}\z/)

        if action_name == "status" && (!Category::STATES.key?(input[:state]) || input[:state] == @category.state)
          raise Catalog::Error, "请选择新的分类状态"
        end

        before = @category.attributes.slice("name", "state", "parent_id", "sort_order", "position", "description", "note")
        @category.assign_attributes(input.slice(*before.keys.map(&:to_sym)))
        @category.image = blob if blob || input[:remove_image] == "1"
        reason = Catalog.archive_reason!(input[:archive_reason] || input[:reason],
          was_archived: before["state"] == "archived", archived: @category.state == "archived")

        @category.save!
        @category.reload
        change = [ before["state"], @category.state ].map { |value| Category::STATES.fetch(value) }.join(" → ") if before["state"] != @category.state
        Log.record!(actor: actor, category: "catalog", action: "category.save", target: @category,
          details: { reason: reason, version: @category.lock_version, transition: change,
            before: before, after: @category.attributes.slice(*before.keys) }.compact)
      end
    end
  end
end
