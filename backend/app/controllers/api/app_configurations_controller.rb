module Api
  class AppConfigurationsController < ActionController::API
    before_action :load_app
    rate_limit to: 600, within: 1.minute, only: :show,
      by: -> { "#{@app.id}:#{IpLocation.client_address(request)}" },
      with: -> {
        response.set_header("Retry-After", "60")
        render json: { code: "rate_limited", message: "请求过于频繁，请稍后重试" }, status: :too_many_requests
      }

    def show
      config = @app.slice(:provider, :appid, :nickname, :status)
      return render json: config, status: :forbidden unless @app.accessible?

      config.merge!(MiniProgramPresentation.for(@app).public_values) if @app.code_capable?
      config[:links] = link_groups.transform_values do |group|
        group.effective.map do |link|
          data = link.slice(:id, :name, :link_type, :url, :params).merge(
            image_url: (api_app_configuration_image_url(@app.provider, @app.appid, link.id, link.image.blob.key) if link.image.attached?)
          )
          data.merge!(name: Link::BUILTIN_TYPES.fetch(link.link_type), url: nil, params: {}, image_url: nil) if link.builtin?
          data
        end
      end
      profile = OrganizationProfile.new
      config[:organization] = profile.public_values
      image = profile.record&.organization_image
      if image&.attached?
        config[:organization][:image_url] = api_app_organization_image_url(@app.provider, @app.appid, image.blob.key)
      end
      config[:contact] = ContactSettings.new.public_values
      render json: config
    end

    def image
      return head :forbidden unless @app.accessible?

      link = link_groups.values.flat_map(&:effective).find { |entry| entry.id.to_s == params[:id] }
      render_image(link&.image)
    end

    def organization_image
      return head :forbidden unless @app.accessible?

      render_image(OrganizationProfile.load_record&.organization_image)
    end

    private

    def render_image(image)
      raise ActiveRecord::RecordNotFound unless image&.attached? && image.blob.key == params[:key]

      StorageConfiguration.refresh!
      send_data image.download, type: image.content_type, disposition: "inline", filename: image.blob.key
    rescue ActiveStorage::FileNotFoundError
      head :not_found
    rescue IntegrationSettings::ConfigurationError
      head :service_unavailable
    end

    def load_app
      response.headers["Cache-Control"] = "no-store"
      @app = App.where(app_type: "mini_program").find_by!(provider: params[:provider], appid: params[:appid])
    end

    def link_groups = PageLinkConfiguration.new(app: @app).groups
  end
end
