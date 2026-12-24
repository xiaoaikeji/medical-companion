module AppointmentCash
  def submit(key: "paying", at: @at, person: @taker.id, pending: false, **discount)
    input = { key: key, values: @values.merge(at: at, requested_taker_id: person, accept_coordination: pending) }
    @ticket = @intake.preview(**input, **discount).ticket unless pending
    @intake.record!(**input, ticket: (pending ? nil : @ticket))
  end

  def configure(version)
    setting = WechatPaySettings.new
    assert setting.save(payment_settings(version).merge("revision" => setting.revision), actor: nil), setting.errors.full_messages
  end

  def start(order, version = "v3", setup: true)
    @attempts = 0
    if setup
      generate_payment_keys
      configure(version)
      stub_wechat(version, :post, version == "v2" ? "/pay/unifiedorder" : "/v3/pay/transactions/jsapi") do |params|
        @attempts += 1
        saved = Order.find_by!(payment_no: params.fetch("out_trade_no"))
        assert_equal "in_flight", saved.payment["prepay_outcome"]
        if version == "v2"
          assert_equal saved.expires_at.strftime("%Y%m%d%H%M%S"), params["time_expire"]
          assert_equal saved.payable.to_s, params["total_fee"]
        else
          assert_equal saved.expires_at.floor, Time.iso8601(params.fetch("time_expire"))
          assert_equal saved.payable, params.dig("amount", "total")
        end
        { "trade_type" => "JSAPI", "prepay_id" => "wx_test_prepay" }
      end
    end
    @pay.checkout!(order.id, client_ip: "127.0.0.1")
    order.reload
    assert_match Payments::NUMBER, order.payment_no
  end

  def data(order, state: "SUCCESS", time: Time.current.floor)
    base = { "out_trade_no" => order.payment_no, "trade_state" => state, "appid" => @mini_program.appid }
    if order.payment["version"] == "v2"
      base.merge("mch_id" => @merchant_id, "trade_type" => "JSAPI", "total_fee" => order.payable.to_s,
        "cash_fee" => order.payable.to_s, "openid" => @identity.openid,
        "transaction_id" => @transaction, "time_end" => time.strftime("%Y%m%d%H%M%S"))
    else
      base["mchid"] = @merchant_id
      return base unless state == "SUCCESS"
      base.merge("amount" => { "total" => order.payable, "payer_total" => order.payable, "currency" => "CNY", "payer_currency" => "CNY" },
        "trade_type" => "JSAPI", "payer" => { "openid" => @identity.openid }, "transaction_id" => @transaction,
        "success_time" => time.iso8601)
    end
  end

  def notify(order, data)
    body, headers = notification_packet(order.payment["version"], "payment", data)
    post api_wechat_payment_notification_path(version: order.payment["version"], config_ref: order.payment["config_ref"], kind: "payment"),
      params: body, headers: headers
  end

  def stub_query(order, &response)
    stub_wechat("v3", :get, "/v3/pay/transactions/out-trade-no/#{order.payment_no}?mchid=#{@merchant_id}", &response)
  end

  def stub_close(order, &response)
    stub_wechat("v3", :post, "/v3/pay/transactions/out-trade-no/#{order.payment_no}/close", status: 204, &response)
  end
end
