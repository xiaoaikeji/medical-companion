module Api
  module MiniProgram
    class PointOperationsController < BaseController
      include AccountPagination
      wrap_parameters false

      class InvalidOperation < StandardError; end

      def index
        return head :not_found unless Points.enabled?

        scope = PointOperation.select(:id, :kind, :amount, :discarded, :created_at)
        render_account_page(scope, "积分明细") do |page|
          entries_by_op = load_entries(page)
          page.map { |row| serialize(row, entries_by_op[row.id] || []) }
        end
      rescue InvalidOperation
        render_error(:conflict, "points_mismatch", "积分账目异常，请稍后重试")
      end

      private

      def load_entries(page)
        return {} if page.empty?

        PointEntry.where(user_id: @user.id, point_operation_id: page.map(&:id))
          .pluck(:point_operation_id, :kind, :points)
          .group_by(&:first)
      end

      # Entries record changes to the ledger. A hold only changes the frozen
      # amount. Converting a hold into a spend reduces both by the same amount.
      def serialize(row, entries)
        kind, amount = row.kind, row.amount
        raise InvalidOperation unless row.id.between?(1, MAX_SAFE_INTEGER) && amount.positive?
        raise InvalidOperation unless row.discarded.is_a?(Hash) && (kind == "return" || row.discarded.empty?)

        delta = entries.sum do |_, entry_kind, points|
          raise InvalidOperation unless entry_kind == kind && !points.zero?
          raise InvalidOperation unless points.positive? == kind.in?(%w[grant manual_add return])

          points
        end

        case kind
        when "grant", "manual_add"
          raise InvalidOperation unless delta == amount
        when "manual_sub", "revoke", "expire", "spend"
          raise InvalidOperation unless delta == -amount
        when "hold", "release"
          raise InvalidOperation if entries.any?
        when "return"
          skipped = row.discarded.sum do |key, units|
            raise InvalidOperation unless key.present? && units.is_a?(Integer) && units.positive?

            units
          end
          raise InvalidOperation unless delta + skipped == amount
        else
          raise InvalidOperation
        end

        {
          id: row.id, kind: kind, amount: amount, balance_delta: delta,
          held_delta: held_delta(kind, amount), created_at: row.created_at.utc.iso8601(3)
        }
      end

      def held_delta(kind, amount)
        case kind
        when "hold" then amount
        when "release", "spend" then -amount
        else 0
        end
      end
    end
  end
end
