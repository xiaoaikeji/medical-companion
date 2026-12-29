module AppointmentRefundChannel
  # Select the configured production path in isolation. Faraday remains the
  # in-memory signed protocol double and is never replaced with a network adapter.
  def configured_runner(id = @row.id, **options)
    assert_operator Faraday.default_adapter, :<=, Faraday::Adapter::Test
    original = Rails.method(:env)
    environment = ActiveSupport::EnvironmentInquirer.new("production")
    Rails.define_singleton_method(:env) { environment }
    klass = @runner.class
    assert_same HttpConnection, PurchasePaymentChannel.transport!
    assert_raises(Payments::Unavailable) { klass.new(id, refund_no: @number, **options, http: Object.new) }
    @runner = klass.new(id, refund_no: @number, **options)
  ensure
    Rails.define_singleton_method(:env, original) if original
  end

  def verify_configured_refund(...)
    configured_runner(...)
    assert_equal "approved", channel_item["status"]
    assert_equal 0, @row.refunded
    assert_nil channel_item["attempted"]
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    assert_equal "processing", channel_item["status"]
    assert_equal true, channel_item["attempted"]
    assert_equal "unknown", channel_item["issue"]
    assert_equal 0, @row.refunded
    assert_equal 1, @sent
    assert_raises(Payments::RefundNotFound) { @runner.run! }
    assert_equal 1, @sent
    assert_equal @number, channel_item["refund_no"]
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
    assert_equal @amount, @row.refunded
    assert_equal @amount, channel_item["payer_refund_cents"]
    assert_equal @reference, channel_item["channel_refund_no"]
    prior = channel_item.deep_dup
    @runner.run!
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal prior, channel_item
    assert_equal 1, @sent
  end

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
