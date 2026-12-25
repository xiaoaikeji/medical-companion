module Appointments
  class BenefitRestoration < RefundRestoration
    def apply!
      @basis = @item.dig("review", "basis")
      raise Catalog::Error, "请核实本单核准依据" unless @basis && @plan && @item["reviewer_id"] &&
        @basis["user_id"] == @user.id && @basis["order_no"] == @order.order_no && @basis["party"] == @item["responsibility"] &&
        @order.benefit_reviews.last == @item && BenefitRequest.note(@order, @item, "review_note").present?
      apply_redemption!
      @item["status"] = @item["follow_up"].empty? ? "succeeded" : "pending"
    end

    private

    def verify_source!
      raise Marketing::Pending unless @order.status == "completed" && @order.payment_status == "covered" &&
        @order.paid == 0 && !@order.payment_no && @item["approval"]["method"] == "manual"
    end

    def points!
      # A retry cannot turn a previously valid credit into a new extension.
      @basis.fetch("batches").each do |batch|
        id = batch["entry"].to_s
        next unless @plan["credits"].key?(id) || @plan["discarded"].key?(id)
        expired = batch["expiry"] && Time.iso8601(batch["expiry"]) <= Time.current
        raise Points::Mismatch unless batch["expired"] == !!expired
      end
      super
    end

    def return_number = @item.fetch("number")
    def return_remark = "完单权益退回"
  end
end
