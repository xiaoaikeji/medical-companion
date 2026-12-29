# Only an unambiguous response can confirm or explicitly reject delivery.
# Keep this stricter parser local to active official-account and group sends.
class NotificationReceipt
  def self.parse(response)
    data = JSON.parse(response.body, allow_duplicate_key: false)
    code = data["errcode"] if data.is_a?(Hash)
    unless code.is_a?(Integer) || (code.is_a?(String) && code.match?(/\A(?:-1|0|[1-9]\d*)\z/))
      raise HttpConnection::Unavailable, "通知发送结果待核实"
    end
    number = code.to_i
    raise HttpConnection::Unavailable, "通知发送结果待核实" if number < -1
    { "errcode" => number, "msgid" => Integer(data["msgid"].to_s, 10, exception: false) }.compact
  rescue JSON::ParserError, TypeError
    raise HttpConnection::Unavailable, "通知发送结果待核实", cause: nil
  end
end
