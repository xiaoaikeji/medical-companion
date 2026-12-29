module Api
  module MiniProgram
    module AccountPagination
      PAGE_SIZE = 20
      MAX_SAFE_INTEGER = 9_007_199_254_740_991

      private

      def render_account_page(scope, label, owner_key: :user_id, &serialize)
        render_account_rows(label, serialize) do |before_id, limit|
          records = scope.where(owner_key => @user.id).order(id: :desc)
          records = records.where("id < ?", before_id) if before_id
          records.limit(limit).to_a
        end
      end

      def render_account_rows(label, serialize)
        query = request.query_parameters
        raw = query["before_id"]
        before_id = Directory.id(raw) if raw.is_a?(String)
        if (query.keys - [ "before_id" ]).any? || !request.raw_post.to_s.empty? || request.request_parameters.any? ||
            (query.key?("before_id") && !before_id&.between?(1, MAX_SAFE_INTEGER))
          return render_error(:bad_request, "invalid_query", "#{label}查询参数无效")
        end

        result = with_current_user do
          rows = yield before_id, PAGE_SIZE + 1
          page = rows.first(PAGE_SIZE)
          items = serialize.call(page)
          { items: items, next_before_id: (page.last.id if rows.size > PAGE_SIZE) }
        end
        render json: result
      end
    end
  end
end
