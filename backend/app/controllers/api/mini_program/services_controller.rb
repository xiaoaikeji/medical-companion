module Api
  module MiniProgram
    class ServicesController < BaseController
      wrap_parameters false

      # A supplied credential must pass the normal account and app checks, even on public reads.
      skip_before_action :require_session, if: -> { action_name.in?(%w[index show cover]) && request.authorization.nil? }
      rate_limit to: 600, within: 1.minute, by: -> { "#{@app.id}:#{IpLocation.client_address(request)}" },
        with: -> {
          response.set_header("Retry-After", "60")
          render_error(:too_many_requests, "rate_limited", "请求过于频繁，请稍后重试")
        }
      before_action :load_catalog

      def index
        page = Directory.id(params.fetch(:page, 1))
        return render_error(:bad_request, "page_invalid", "页码无效") unless page && page <= 1_000_000

        category_id = Directory.id(params[:category_id])
        if params.key?(:category_id) && !@catalog.category?(category_id)
          return render_error(:unprocessable_content, "category_unavailable", "服务分类不可用，请重新选择")
        end

        result = @catalog.list(category_id, page)
        if page == 1 && category_id.nil?
          presentation = MiniProgramPresentation.for(@app)
          result.merge!(presentation.public_home(@catalog))
          result.merge!(presentation.public_second_home(@catalog))
          shortcuts = presentation.public_service_shortcuts(@catalog)
          result[:service_shortcuts] = shortcuts if shortcuts.present?
          banner = presentation.public_service_banner
          result[:service_banner] = banner if banner && @catalog.available?(banner.fetch(:service_id))
        end
        render json: result
      end

      def show
        item = @catalog.detail(Directory.id(params[:id]))
        return render_error(:not_found, "service_unavailable", "该服务暂不可用，请重新选择") unless item

        render json: item
      end

      def cover
        id = Directory.id(params[:id])
        blob = @catalog.cover(id)
        return head :not_found unless blob && ActiveSupport::SecurityUtils.secure_compare(cover_key(id, blob), params[:key])

        StorageConfiguration.refresh!
        send_data blob.download, type: blob.content_type, disposition: "inline"
      rescue ActiveStorage::FileNotFoundError
        head :not_found
      rescue IntegrationSettings::ConfigurationError
        head :service_unavailable
      end

      private

      def cover_url(id, blob)
        api_mini_program_service_cover_url(@app.appid, id, cover_key(id, blob), area_id: @area.id)
      end

      # Bind the public URL to one installation, open area and current service attachment.
      def cover_key(id, blob)
        secret = Rails.application.key_generator.generate_key("service-cover")
        OpenSSL::HMAC.hexdigest("SHA256", secret, [ @app.id, @app.appid, @area.id, id, blob.id, blob.key ].to_json)
      end

      def load_catalog
        keys = action_name == "index" ? %w[area_id category_id page] : %w[area_id]
        unless request.request_parameters.empty? && (request.query_parameters.keys - keys).empty?
          return render_error(:bad_request, "invalid_query", "请核对服务查询条件")
        end

        @area = Area.opened.find_by(id: Directory.id(params[:area_id]))
        return render_error(:unprocessable_content, "area_unavailable", "地区未开放，请重新选择") unless @area

        @catalog = Directory::ServiceCatalog.new(@area, cover_url: method(:cover_url))
      end
    end
  end
end
