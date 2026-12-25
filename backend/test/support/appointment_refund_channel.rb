module AppointmentRefundChannel
  def receipt(state, cash: nil, query: false)
    keys = { "out_trade_no" => @row.payment_no, "transaction_id" => @transaction }
    refund = { "out_refund_no" => @number, "refund_id" => @reference }
    if @version == "v2"
      refund.merge!("refund_fee" => @amount.to_s, "refund_status" => state)
      refund["cash_refund_fee"] = cash.to_s if cash
      if query
        keys["refund_count"] = "1"
        refund = refund.transform_keys { |key| "#{key}_0" }
      end
      keys.merge("total_fee" => @row.paid.to_s).merge(refund)
    else
      keys.merge(refund).merge("status" => state, "amount" => { "total" => @row.paid, "refund" => @amount,
        "currency" => "CNY", "payer_refund" => cash }.compact)
    end
  end

  def send_once(&block)
    stub_wechat(@version, :post, @version == "v2" ? "/secapi/pay/refund" : "/v3/refund/domestic/refunds") do |params|
      assert_equal @number, params["out_refund_no"]
      assert_equal @row.payment_no, params["out_trade_no"]
      assert_equal @amount, @version == "v2" ? params["refund_fee"].to_i : params.dig("amount", "refund")
      assert channel_item["attempted"]
      @sent += 1
      block ? block.call : receipt("PROCESSING")
    end
    @runner.run!
  end

  def lookup(status: 200, &block)
    v2 = @version == "v2"
    stub_wechat(@version, v2 ? :post : :get, v2 ? "/pay/refundquery" : "/v3/refund/domestic/refunds/#{@number}", status: status) do
      block.call
    end
  end

  def notice(payload, bad: false)
    if @version == "v3"
      payload["refund_status"] = payload.delete("status")
      payload["mchid"] = @merchant_id
    end
    body, headers = notification_packet(@version, "refund", payload)
    post api_wechat_payment_notification_path(version: @version, config_ref: @row.payment["config_ref"], kind: "refund"),
      params: bad ? body + " " : body, headers: headers
  end
end
