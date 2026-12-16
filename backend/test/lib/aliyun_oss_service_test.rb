require "test_helper"
require "active_storage/service/aliyun_oss_service"

class AliyunOssServiceTest < ActiveSupport::TestCase
  test "the published V4 request example produces the expected signature with a fixture key" do
    client = Aliyun::OssClient.new(bucket: "examplebucket", region: "cn-hangzhou",
      access_key_id: "fixture-access-id", access_key_secret: "yourAccessKeySecret")
    authorization = client.send(:authorization, "PUT", "/exampleobject", "", {
      "content-disposition" => "attachment", "content-length" => "3", "content-md5" => "ICy5YqxZB1uWSwcVLSNLcA==",
      "content-type" => "text/plain", "x-oss-content-sha256" => "UNSIGNED-PAYLOAD", "x-oss-date" => "20250411T064124Z"
    })
    assert_includes authorization, "20250411/cn-hangzhou/oss/aliyun_v4_request"
    assert authorization.end_with?("Signature=d3694c2dfc5371ee6acd35e88c4871ac95a7ba01d3a2f476768fe61218590097")
    assert_not_includes client.inspect, "yourAccessKeySecret"
  end

  test "the media pipeline uploads, reads and purges via OSS while previously stored files remain readable" do
    old_registry, old_service = ActiveStorage::Blob.services, ActiveStorage::Blob.service
    previous = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("older file"), filename: "retained.txt")
    settings = { "aliyun_oss" => { "bucket" => "fixture-bucket", "region" => "cn-hangzhou",
      "access_key_id" => "fixture-access-id", "access_key_secret" => "fixture-access-secret" } }
    registry = ActiveStorage::Service::Registry.new(Rails.application.config.active_storage.service_configurations)
    oss = IntegrationSettings.with_snapshot(settings) { registry.fetch("aliyun_oss") }
    ActiveStorage::Blob.services = registry
    ActiveStorage::Blob.service = oss
    image = file_fixture("storage.png")
    upload = Rack::Test::UploadedFile.new(image, "image/png")
    storage = {}
    requests = []
    server = Object.new
    server.define_singleton_method(:request) do |request, &read|
      requests << request
      method, path = request.method, request.path
      code, body = if method == "PUT"
        storage[path] = request.body_stream.read
        [ "200", "" ]
      elsif method == "DELETE"
        storage.delete(path)
        [ "204", "" ]
      elsif path.start_with?("/?list-type=")
        [ "200", "<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>" ]
      elsif storage.key?(path)
        bytes = storage.fetch(path)
        if (range = request["Range"])
          first, last = range.delete_prefix("bytes=").split("-").map(&:to_i)
          [ "206", bytes[first..last] ]
        else
          [ "200", bytes ]
        end
      else
        [ "404", "" ]
      end
      response = Net::HTTPResponse::CODE_TO_OBJ.fetch(code).new("1.1", code, "")
      response.define_singleton_method(:read_body) { |&stream| stream ? stream.call(body) : body }
      response.define_singleton_method(:body) { body }
      read.call(response)
      response
    end
    transport = lambda do |host, port, **options, &block|
      assert_equal "fixture-bucket.oss-cn-hangzhou.aliyuncs.com", host
      assert_equal 443, port
      assert options.fetch(:use_ssl)
      block.call(server)
    end

    original_transport = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*args, **options, &block| transport.call(*args, **options, &block) }
    blob = MediaUpload.attach(upload, as: :profile_photo) { |uploaded| uploaded }
    assert_equal "aliyun_oss", blob.service_name
    assert_equal "older file", previous.reload.download
    assert_equal image.binread, blob.reload.download
    chunks = []
    blob.download { |chunk| chunks << chunk }
    assert_equal image.binread, chunks.join
    assert_equal image.binread.byteslice(1, 3), oss.download_chunk(blob.key, 1...4)
    assert oss.exist?(blob.key)
    blob.purge
    assert_not oss.exist?(blob.key)
    assert_raises(ActiveStorage::FileNotFoundError) { oss.download(blob.key) }
    assert_empty storage
    put = requests.find { |request| request.method == "PUT" }
    assert_equal Digest::MD5.base64digest(image.binread), put["Content-MD5"]
    assert_match(/\AOSS4-HMAC-SHA256 Credential=fixture-access-id\//, put["Authorization"])
    assert_not_includes put["Authorization"], "fixture-access-secret"
  ensure
    Net::HTTP.define_singleton_method(:start, original_transport) if original_transport
    ActiveStorage::Blob.services = old_registry if old_registry
    ActiveStorage::Blob.service = old_service if old_service
    previous&.purge
  end
end
