module Api
  module MiniProgram
    class PointBatchesController < BaseController
      include AccountPagination
      wrap_parameters false

      KINDS = %w[grant manual_add return].freeze

      def index
        return head :not_found unless Points.enabled?

        render_account_rows("积分批次", method(:serialize_page)) do |before_id, limit|
          Points::AccountPage.batches_for(@user.id, before_id: before_id, limit: limit)
        end
      rescue Points::Mismatch
        render_error(:conflict, "points_mismatch", "积分账目异常，请稍后重试")
      end

      private

      def serialize_page(page)
        page.map do |row|
          raise Points::Mismatch unless row.id.between?(1, MAX_SAFE_INTEGER) && KINDS.include?(row.kind)
          raise Points::Mismatch unless row.available >= 0 && row.held >= 0 && (row.available + row.held).between?(1, MAX_SAFE_INTEGER)
          raise Points::Mismatch if row.expires_at && row.expires_at < row.created_at

          {
            id: row.id, kind: row.kind, available: row.available, held: row.held,
            created_at: row.created_at.utc.iso8601(3), expires_at: row.expires_at&.utc&.iso8601(3)
          }
        end
      end
    end
  end
end
