# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  # Redact the complete interruption form and feedback, including nested reasons.
  :termination, :interruption, :completion_reason, :feedback, :evidence, :commission,
  /\A(?:photos|review_note)(?:\z|\[|%5b)/i,
  # Filter the entire form payload, including newly added fields and query-string variants.
  /\A(?:app|map|notification_settings|storage_settings|wechat_pay|credentials)(?:\z|\[|%5b)/i,
  /\A(?:contact|organization|refund|group_notice)(?:\z|\[|%5b)/i,
  # SQL bind logging sees these JSON columns as a whole, including legacy values.
  /\A(?:settings|details|audit|note|role_version|payload|response_data|error_message|payment_data|refund_data)\z/i,
  /\A(?:name|remark|gender|age)\z/i,
  /\A(?:taker|qualification|binding_form|area|hospital|directory_reason|booking_settings|setting_token)(?:\z|\[|%5b)/i,
  /\Alevel(?:\z|\[|%5b)/i, :membership, :gift, :review, :confirmation, :adjustment, :point_settings, :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  /\Apayment\z/i, :payer_id, :prepay_id, :config_ref, :snapshot, :order_form, :idempotency_key, :request_digest,
  :id_number, :insurance_number, :emergency_contact, :care_needs, :birthday, :patient_form, /\Aprofile\z/i,
  :arrival, :verification_code, :review_note, :contact_result, :checkin, :coordinates, :photo, /\A(?:lat|lng)\z/i,
  :mobile, :phone, :authorization, :private_key, :auth_code, :pre_auth_code, :state, :signature, :echostr, :ticket, :xml, :database_url, :redis_url,
  :ciphertext, :req_info, :webhook, :verification_pem, :wechatid, :userstr, /\Aprivacy\z/i, :buttons, :media_id, :head_image, :proof_id,
  :background, :page_query, :notification_content, :reply_content, :reply_rules, :template_binding, :reply_binding,
  :openid, :unionid, :sessions, :login_profile, :first_ip, /\A(?:ak|key|endpoint|notify_origin)\z/i,
  /\A(?:js_)?code\z/i, /\Aq\z/i, /\Afiles?\z/i
]

# Rails logs malformed JSON bodies before parameter filters can run.
module RedactedParameterParseLogging
  private

  def log_parse_error_once
    @parse_error_logged ||= (logger || Rails.logger).debug("Error occurred while parsing request parameters.")
  end
end

ActionDispatch::Request.prepend(RedactedParameterParseLogging)
