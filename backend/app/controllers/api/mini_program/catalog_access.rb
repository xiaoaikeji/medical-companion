module Api
  module MiniProgram
    module CatalogAccess
      class InvalidInput < StandardError; end
      class ClosedArea < StandardError; end

      private

      def catalog_query!(*optional)
        query = request.query_parameters
        unless request.raw_post.to_s.empty? && request.request_parameters.empty? && query.key?("area_id") &&
            (query.keys - [ "area_id", *optional ]).empty? && request.query_string.split("&", -1).size == query.size &&
            query.values.all? { |value| value.is_a?(String) }
          raise InvalidInput
        end
        query.transform_values { |value| catalog_id!(value) }
      end

      def catalog_id!(value)
        id = Directory.id(value)
        raise InvalidInput unless id && id <= AccountPagination::MAX_SAFE_INTEGER
        id
      end

      def catalog_area!(id)
        Category.synchronize!(shared: true)
        Area.opened.lock("FOR SHARE NOWAIT").find_by(id: id) || raise(ClosedArea)
      end

      def with_catalog_access
        owner = @user.id
        result = ApplicationRecord.uncached do
          with_current_user do
            raise MiniProgramSession::Expired unless @user.id == owner
            yield
          end
        end
        render json: result
      rescue InvalidInput, JSON::ParserError
        render_error(:bad_request, "invalid_query", "请核对查询条件和收藏内容")
      rescue ClosedArea
        render_error(:unprocessable_content, "area_unavailable", "地区未开放，请重新选择")
      rescue ActiveRecord::RecordNotFound
        head :not_found
      rescue Catalog::Error, Patients::Denied, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
        render_error(:conflict, "catalog_unavailable", "暂时无法核实，请刷新后重试")
      end
    end
  end
end
