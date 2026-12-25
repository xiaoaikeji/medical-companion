module Appointments
  # Record a finding for a single original payment. No disbursement, commission
  # posting, or change of the base service's completion state happens here.
  class OvertimeReview
    def self.record!(admin, id, version:, segment:, decision:, note:, checks:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        PaymentReceiver.locked(scope.appointments.where(id: id)) do |parent|
          raise Catalog::Error, "原单已变化，请刷新" unless version == parent.lock_version
          rows = OvertimeLedger.new(parent).rows
          row = rows.find { |r| r.id == segment }
          unless row && row.checkout["parent_id"] == parent.id && row.user_id == parent.user_id && row.app_id == parent.app_id &&
              row.payment_status == "paid" && row.refund_status == "none" && !row.payment_review? &&
              row.payment["transaction_no"] && row.payment["paid_cents"] == row.paid && row.paid == row.payable &&
              !row.details["extra_review"] &&
              checks.is_a?(Array) && (%w[receipt usage] - checks).empty?
            raise Catalog::Error, "请逐项核实本段收款和实际履行"
          end
          Completion.verify_round!(parent)
          OvertimeRules.verify_segment!(parent, row)
          balance = RefundBalance.new(row)
          raise Catalog::Error, "请先核实本段收款与退款记录" if balance.reconcile || row.refund_items.any?
          balance.verify_receipt!
          reason = Change.note(note)
          review = { "decision" => decision, "at" => Time.current.iso8601(6), "admin_id" => actor.id, "note" => reason,
            "payment_no" => row.payment_no, "number" => row.order_no }
          case decision
          when "unused"
            unless row.status == "scheduled" && !row.fulfillment["started_at"]
              raise Catalog::Error, "不能按未履行处理"
            end
            if rows.any? { |r| r.id > row.id && r.status != "cancelled" }
              raise Catalog::Error, "请先核实后续加时段，避免改变原履行时段"
            end
            review["refund_due"] = row.paid - row.refunded
            row.status = "cancelled"
          when "partial"
            unless row.status == "pending_completion" && row.details["partial"] &&
                row.fulfillment["started_at"] && row.fulfillment["ended_at"]
              raise Catalog::Error, "请核实本段实际起止"
            end
          else
            raise Catalog::Error, "请核实处理方式"
          end
          row.update!(details: row.details.except("extension_state").merge("extra_review" => review))
          Overtime.record!(parent, "extra_#{decision}", actor: actor, row: row, note: reason)
        end
      end
    end
  end
end
