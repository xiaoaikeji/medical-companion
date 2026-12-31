module Directory
  class SettingsForm
    include ActiveModel::Model

    # Each page shows and saves one group. Keys are the page's section parameter.
    SECTIONS = {
      "conditions" => [ "预约条件", %w[default_area_id max_days verify_mobile hospital_enabled] ],
      "limits" => [ "履约时限", %w[reply_minutes payment_minutes accept_minutes wait_minutes complete_hours] ],
      "reminders" => [ "提醒时间", %w[material_minutes material_lead booking_leads] ],
      "records" => [ "档案行程", [ "patient_limit", *Directory::TRAVEL.keys ] ]
    }.freeze

    attr_accessor :default_area_id, :hospital_enabled, :verify_mobile, :max_days, :reply_minutes, :payment_minutes, :accept_minutes, :wait_minutes, :complete_hours, :material_minutes, :material_lead, :booking_leads, :patient_limit, :same_site_minutes, :other_site_minutes
    attr_reader :tokens

    def initialize(booking:, actor:, values: nil, tokens: nil, keys: Change::SETTING_KEYS)
      @actor = actor
      @keys = keys
      @default_before = Area.opened.find_by(id: Directory.id(booking.settings["default_area_id"]))
      shown = { "max_days" => booking.settings["max_days"].to_s, "default_area_id" => @default_before&.id.to_s, "hospital_enabled" => booking.settings["hospital_enabled"] == true ? "1" : "0" }
      shown["verify_mobile"] = { true => "1", false => "0" }.fetch(booking.settings["verify_mobile"], "")
      shown["payment_minutes"] = booking.settings.fetch("payment_minutes", 15).to_s
      shown["accept_minutes"] = booking.settings.fetch("accept_minutes", 15).to_s
      shown["complete_hours"] = booking.settings.fetch("complete_hours", 24).to_s
      shown["wait_minutes"] = booking.settings.fetch("wait_minutes", 30).to_s
      notifications = Setting.find_by(key: "notifications") || Setting.new(key: "notifications", settings: {})
      shown["material_minutes"] = booking.settings["material_minutes"].to_s
      shown["material_lead"] = Change.values("material_lead", notifications)["material_lead"].to_s
      shown["booking_leads"] = Appointments::BookingReminder.leads(notifications)&.join("，").to_s
      shown["reply_minutes"] = booking.settings["reply_minutes"].to_s
      shown["patient_limit"] = Directory.patient_limit(booking).to_s
      Directory::TRAVEL.each { |key, default| shown[key] = booking.settings.fetch(key, default).to_s }
      super(values || shown)
      @tokens = tokens || shown.slice(*keys).to_h do |kind, value|
        [ kind, verifier.generate([ value, Change.revision(kind, Change::NOTIFICATION_KEYS.include?(kind) ? notifications : booking, booking) ], purpose: purpose(kind)) ]
      end
    end

    def edits!
      @keys.each_with_object({}) do |kind, edits|
        value = public_send(kind)
        token = tokens[kind]
        next if kind.in?(%w[material_minutes material_lead booking_leads]) && value.nil? && token.nil?
        next if kind == "verify_mobile" && value.nil? && token.nil?
        value = "" if kind == "verify_mobile" && value.nil?
        next if Directory::TRAVEL.key?(kind) && value.nil? && token.nil?
        next if kind.in?(%w[max_days reply_minutes payment_minutes accept_minutes wait_minutes complete_hours patient_limit]) && value.nil? && token.nil?
        before, revision = verifier.verified(token, purpose: purpose(kind)) if token.is_a?(String)
        unless value.is_a?(String) && before.is_a?(String) && revision.is_a?(String)
          raise Change::Conflict, "表单不完整或已失效，请刷新后重试"
        end
        edits[kind] = { value: value, revision: revision } if value != before
      end
    end

    def selected_area
      return @default_before if @default_before&.id.to_s == default_area_id

      Area.opened.find_by(id: Directory.id(default_area_id))
    end

    def hospital_enabled? = hospital_enabled == "1"

    private

    def verifier = Rails.application.message_verifier("peizhen_booking_settings")
    def purpose(kind) = "booking-settings:#{@actor.id}:#{kind}"
  end
end
