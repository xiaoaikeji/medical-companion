module Admins
  class FinancialRecordsController < BaseController
    before_action :require_financial_access!
    REFUND_LABELS = { "requested" => "待审核", "approved" => "已通过", "rejected" => "已拒绝",
      "processing" => "退款中", "failed" => "退款失败", "succeeded" => "已退款" }.freeze

    def index
      kind = request.path_parameters.fetch(:kind)
      @refunds = kind == "refunds"
      @filters = params.permit(:date_range, :q, :status).to_h.symbolize_keys.compact_blank
      provider = Rails.application.config.x.payments.receiver
      @refund_options = REFUND_LABELS
      if @refunds && provider == Appointments::PaymentReceiver
        @refund_options = REFUND_LABELS.merge("verify" => "退款待核账", "restore" => "权益待处理")
      end
      @filters.delete(:status) unless @refunds && @refund_options.key?(@filters[:status])
      days = list_filter_days(@filters[:date_range])
      return render :index, status: :unprocessable_content unless days

      # A project supplies its authorized, read-only relation. Keep SQL and storage for orders in the project.
      @records = []
      return unless provider.respond_to?(:financial_records)

      source = provider.financial_records(kind: kind, admin: current_admin)
      table = source.klass.quoted_table_name
      rows = source.klass.unscoped.from(source, source.klass.table_name).readonly
      case @filters[:status]
      when "verify" then rows = rows.where.not(refund_issue: nil)
      when "restore" then rows = rows.where(benefits_pending: true)
      when nil then nil
      else rows = rows.where("#{table}.status = ?", @filters[:status])
      end
      if @filters[:q]
        term = "%#{ApplicationRecord.sanitize_sql_like(@filters[:q].strip)}%"
        columns = %w[order_no payment_no] + [ @refunds ? "refund_no" : "transaction_no" ]
        columns << "channel_refund_no" if @refunds && provider == Appointments::PaymentReceiver
        columns << "original_number" if provider == Appointments::PaymentReceiver
        rows = rows.where(columns.map { |column| "#{table}.#{column} LIKE :term" }.join(" OR "), term: term)
      end
      rows = rows.where("recorded_at >= ?", days.begin.in_time_zone.utc) if days.begin
      rows = rows.where("recorded_at < ?", days.end.tomorrow.in_time_zone.utc) if days.end
      rows = rows.order(Arel.sql("recorded_at DESC NULLS LAST, id DESC"))
      rows = rows.order(Arel.sql("refund_no DESC")) if @refunds
      @pagy, @records = pagy(:offset, rows, limit: 20)
      # Only this receiver projects the actual appointment primary key as the row id.
      if provider == Appointments::PaymentReceiver
        @fee_links = Memberships.access(current_admin, user_access).include?(:read)
        @card_links = Marketing.access("plan", current_admin, user_access).include?(:records)
        @appointment_ids = user_access.orders.appointments.where(id: @records.map { |r| r[:original_id] || r.id }).ids
      end
      if @pagy.page > @pagy.last
        filters = @filters.merge(page: @pagy.last)
        redirect_to(@refunds ? admins_refund_records_path(filters) : admins_payment_records_path(filters))
      end
    end

    private

    def require_financial_access!
      render file: Rails.public_path.join("403.html"), layout: false, status: :forbidden unless current_admin.view_financial_records?
    end
  end
end
