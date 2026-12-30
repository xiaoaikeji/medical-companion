require "test_helper"

class ServiceCoversTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @admin = create_authorized_admin!(username: "cover_operator", role: "operator")
    sign_in @admin
    App.create!(provider: "wechat", appid: "cover_service", status: "active")
    @category = Category.create!(name: "就医陪诊", kind: "service")
    @service = Service.new
  end

  test "new, replace, old forms and clear share one versioned form and only audit the action" do
    get new_admins_service_path
    assert_select 'form[enctype="multipart/form-data"] input[type=file][name="service[image]"]'
    create_with_cover
    assert_cover_log "add", "上传"
    saved = @service.attributes.slice(*Service::FIELDS)
    get admins_service_path(@service)
    assert_select "img[src=?]", image_admins_service_path(@service)
    get edit_admins_service_path(@service)
    assert_select '[data-image-remove-value][value="0"]'
    get image_admins_service_path(@service)
    assert_response :ok
    assert_equal "image/png", response.media_type
    first = @service.image.blob
    assert_equal first.download, response.body.b

    version = @service.lock_version
    update_with(image: fixture_file_upload("cover.jpg", "image/jpeg"))
    assert_response :see_other
    assert_equal version + 1, @service.reload.lock_version
    assert_cover_log "replace", "更换"
    refute_equal first.id, @service.image.blob.id
    current = @service.image.blob.id
    update_with
    assert_response :see_other
    assert_equal current, @service.reload.image.blob.id
    update_with(remove_image: "1", lock_version: version.to_s)
    assert_response :unprocessable_content
    assert_select '[data-image-remove-value][value="0"]'
    assert_equal current, @service.reload.image.blob.id

    version = @service.lock_version
    update_with(remove_image: "1")
    assert_response :see_other
    assert_equal version + 1, @service.reload.lock_version
    assert_cover_log "remove", "移除"
    assert_equal saved, @service.attributes.slice(*Service::FIELDS)
    assert_not @service.image.attached?
    get image_admins_service_path(@service)
    assert_response :not_found
  end

  test "preview, invalid upload, stale version, failed service validation and rollback preserve the original" do
    create_with_cover
    original = @service.image.blob
    version = @service.lock_version
    assert_no_difference [ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count", "Log.where(action: 'service.save').count" ] do
      patch admins_service_path(@service), params: { service: input.merge(image: png), forecast_preview: "1" }
      assert_response :ok
      assert_includes response.body, "封面未保存"
      assert_select "#service-forecast [data-forecast]"
      assert_select 'button[name="forecast_preview"][formaction$="#service-forecast"]'
      patch admins_service_path(@service), params: { service: input.merge(remove_image: "1"), forecast_preview: "1" }
      assert_response :ok
      update_with(image: fixture_file_upload("storage.png", "image/jpeg"))
      assert_response :unprocessable_content
      assert_select "#image-error"
      update_with(image: original.signed_id)
      assert_response :unprocessable_content
      update_with(image: png, remove_image: "1")
      assert_response :unprocessable_content
      update_with(image: png, lock_version: "-1")
      assert_response :unprocessable_content
      update_with(image: png, name: "")
      assert_response :unprocessable_content
      failure = ->(log) { raise ActiveRecord::StatementInvalid, "rollback" if log.action == "service.save" }
      Log.set_callback(:create, :before, failure)
      begin
        update_with(image: png)
        assert_response :unprocessable_content
        update_with(remove_image: "1")
        assert_response :unprocessable_content
      ensure
        Log.skip_callback(:create, :before, failure)
      end
    end
    assert_equal version, @service.reload.lock_version
    assert_equal original.id, @service.image.blob.id
    assert_equal original.download, @service.image.download
  end

  test "zero service prices stay in yuan beside the field on both forms" do
    assert_no_difference "Service.count" do
      post admins_services_path, params: { service: input.merge(price: "0") }
    end
    assert_response :unprocessable_content
    assert_select "#service_price.is-invalid[aria-describedby='price-error'][value='0']"
    assert_select "#price-error", text: "必须大于 0 元"
    assert_select "#service-forecast", count: 0

    create_with_cover
    update_with(price: "0", original_price: "0", duration: "0")
    assert_response :unprocessable_content
    assert_select "#service_price.is-invalid[aria-invalid=true][value='0']"
    assert_select "#price-error", text: "必须大于 0 元"
    assert_select "#original_price-error", text: "必须大于 0 元"
    assert_select "#duration-error", text: "必须大于 0 分钟"
    assert_equal 29_800, @service.reload.price
  end

  test "readers may see the image but cannot upload, and losing catalog access blocks direct requests" do
    create_with_cover
    original = @service.image.blob
    reader = create_authorized_admin!(username: "cover_reader", role: "customer_service")
    sign_in reader
    get image_admins_service_path(@service)
    assert_response :ok
    assert_no_difference "ActiveStorage::Blob.count" do
      update_with(image: png)
      assert_response :forbidden
      update_with(remove_image: "1")
      assert_response :forbidden
    end
    Setting.find_by!(key: "admin_user_access:#{reader.id}").destroy!
    get image_admins_service_path(@service)
    assert_response :forbidden
    assert_equal original.id, @service.reload.image.blob.id
  end

  private

  def assert_cover_log(action, label)
    log = Log.where(target_type: "Service", target_id: @service.id, action: "service.save").order(:id).last
    assert_equal action, log.details["cover_change"]
    assert_equal @service.lock_version, log.details["version"]
    assert_equal label, OperationLogDetails.for(log).rows["项目封面"]
    refute_match(/storage\.png|cover\.jpg|blob_id|image_url|cover_url|\/admins\//, log.details.to_json)
    refute_includes log.details.to_json, @service.image.blob.key if @service.image.attached?
  end

  def png = fixture_file_upload("storage.png", "image/png")

  def input
    { name: "门诊陪同", category_id: @category.id, price: "298", original_price: "328", state: "selling",
      duration: "240", location_type: "hospital", sort: "1", no_skill_required: "1", requires_presence: "1",
      intro: "协助办理手续", position: "首页", lock_version: @service.lock_version.to_s }
  end

  def create_with_cover
    post admins_services_path, params: { service: input.merge(image: png) }
    assert_response :see_other
    @service = Service.sole
    assert @service.image.attached?
  end

  def update_with(**changes)
    patch admins_service_path(@service), params: { service: input.merge(changes) }
  end
end
