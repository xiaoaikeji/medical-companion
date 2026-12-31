class Link < ApplicationRecord
  DNS_LABEL = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/i
  POSITIONS = { "home_banner" => "首页轮播", "profile_menu" => "我的菜单（用户端）", "staff_menu" => "我的菜单（服务者端）" }.freeze
  # 用户端“我的”的固定功能：名称固定，没有链接、参数和图标。
  BUILTIN_TYPES = { "bind_phone" => "绑定手机号", "settings" => "账号设置", "logout" => "退出登录" }.freeze
  TYPES = {
    "none" => "仅展示", "page" => "内部页面", "tab" => "底部 Tab",
    "webview" => "网页", "miniprogram" => "其他小程序", "contact" => "客服", "location" => "地图导航"
  }.merge(BUILTIN_TYPES).freeze
  STAFF_TYPES = %w[none webview miniprogram contact location].freeze
  STATUSES = { "active" => "已启用", "disabled" => "已停用" }.freeze
  PAGE_DESTINATIONS = {
    "/pages/ucenter/organization" => "关于我们",
    "/pages/ucenter/feedback" => "意见反馈"
  }.freeze
  TAB_DESTINATIONS = {
    "/pages/index/index" => "首页", "/pages/ucenter/index" => "我的"
  }.freeze
  MINI_PROGRAM_PATH = %r{\A/?[a-zA-Z0-9_-]+(?:/[a-zA-Z0-9_-]+)*\z}

  belongs_to :app, optional: true
  has_one_attached :image
  normalizes :name, :url, with: ->(value) { value.strip.presence }
  scope :ordered, -> { order(:sort_order, :id) }

  validates :position, inclusion: { in: POSITIONS.keys, message: "请选择有效的展示位置" }
  validates :name, presence: { message: "请填写名称" }, length: { maximum: 120, too_long: "名称最多 120 个字符" }
  validates :link_type, inclusion: { in: TYPES.keys, message: "请选择有效的点击行为" }
  validates :status, inclusion: { in: STATUSES.keys, message: "请选择有效的状态" }
  validates :sort_order, numericality: { only_integer: true, in: (-2**31)...(2**31), message: "请输入有效的排序整数" }
  validates :url, length: { maximum: 2048, too_long: "链接最多 2048 个字符" }
  validate :supported_app
  validate :banner_image_required
  validate :destination_valid
  validate :type_supported_in_position
  validate :builtin_fields_fixed
  validate :builtin_type_unchanged, on: :update
  validates :link_type, uniqueness: { scope: %i[app_id position], message: "此配置范围已添加该功能" }, if: :builtin?

  def self.types_for(position)
    case position
    when "profile_menu" then TYPES
    when "staff_menu" then TYPES.slice(*STAFF_TYPES)
    else TYPES.except(*BUILTIN_TYPES.keys)
    end
  end

  def builtin? = BUILTIN_TYPES.key?(link_type)
  def active? = status == "active"
  def banner? = position == "home_banner"
  def item_label = banner? ? "轮播图" : "菜单项"

  private

  def supported_app
    errors.add(:app, "首期支持微信小程序") if app_id && !app&.code_capable?
  end

  def banner_image_required
    errors.add(:image, "请上传轮播图") if banner? && !image.attached?
  end

  def type_supported_in_position
    return unless POSITIONS.key?(position) && TYPES.key?(link_type)

    errors.add(:link_type, "此展示位置不支持该点击行为") unless self.class.types_for(position).key?(link_type)
  end

  def builtin_fields_fixed
    return unless builtin?

    errors.add(:name, "固定功能的名称不可修改") if name != BUILTIN_TYPES[link_type]
    errors.add(:image, "固定功能不支持自定义图标") if image.attached?
  end

  def builtin_type_unchanged
    return unless link_type_changed? && BUILTIN_TYPES.keys.intersect?([ link_type_was, link_type ])

    errors.add(:link_type, "固定功能的点击行为不能转换")
  end

  def destination_valid
    unless params.is_a?(Hash)
      errors.add(:params, "参数必须是对象")
      return
    end
    if link_type != "miniprogram" && params.any?
      errors.add(:params, "当前点击行为没有页面参数")
    end

    case link_type
    when "none", "contact", "location", *BUILTIN_TYPES.keys
      errors.add(:url, "当前点击行为无需填写链接") if url.present?
    when "page"
      errors.add(:url, "请选择支持的内部页面") unless PAGE_DESTINATIONS.key?(url)
    when "tab"
      errors.add(:url, "请选择底部导航页面") unless TAB_DESTINATIONS.key?(url)
    when "webview"
      errors.add(:url, "请输入业务域名下的 HTTPS 网址（不含端口）") unless webview_url?
    when "miniprogram"
      validate_mini_program_target
    end
  end

  def validate_mini_program_target
    target = params["target_appid"]
    unless target.is_a?(String) && target.match?(/\A[a-zA-Z0-9_-]{1,100}\z/)
      errors.add(:target_appid, "请填写目标微信小程序的 AppID")
    end
    if url.present? && !MINI_PROGRAM_PATH.match?(url)
      errors.add(:url, "请填写目标页面路径，页面参数请单独填写")
    end
    query = params["query"]
    if params.key?("query") && (url.blank? || !query.is_a?(Hash) ||
        !query.all? { |key, value| key.is_a?(String) && key.present? && value.is_a?(String) })
      errors.add(:params, "请填写目标页面路径，并使用不重复的键名，格式如 from=home_banner")
    end
    errors.add(:params, "包含无效的页面参数") if params.except("target_appid", "query").any?
  end

  def webview_url?
    return false unless %r{\Ahttps://[a-z0-9.-]+(?:[/?#]|\z)}i.match?(url.to_s)

    uri = URI.parse(url)
    labels = uri.host.to_s.split(".", -1)
    uri.is_a?(URI::HTTPS) && labels.size >= 2 && labels.last.match?(/[a-z]/i) &&
      labels.all? { |label| DNS_LABEL.match?(label) }
  rescue URI::InvalidURIError
    false
  end
end
