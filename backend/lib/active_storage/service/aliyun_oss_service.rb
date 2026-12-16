module ActiveStorage
  class Service::AliyunOssService < Service
    REQUIRED = %i[access_key_id access_key_secret region bucket].freeze

    def self.settings(env: ENV, credentials: Rails.application.credentials)
      values = REQUIRED.index_with do |key|
        IntegrationSettings.read(:aliyun_oss, key, env_key: StorageConfiguration.env_key("aliyun_oss", key), env: env, credentials: credentials)
      end
      missing = REQUIRED.select { |key| values[key].nil? }
      raise IntegrationSettings::ConfigurationError, "阿里云 OSS 未配置：#{missing.join('、')}" if missing.any?

      values.transform_values! { |value| value.is_a?(String) ? value.strip : value }
      invalid = REQUIRED.reject do |key|
        value = values.fetch(key)
        case key
        when :region, :bucket then StorageConfiguration.valid_value?("oss_#{key}", value)
        when :access_key_id then value.is_a?(String) && value.match?(/\A[a-zA-Z0-9_-]{1,4096}\z/)
        else value.is_a?(String) && value.length <= 4096 && !value.match?(/\s/) && !IntegrationSettings.redacted_value?(value)
        end
      end
      raise IntegrationSettings::ConfigurationError, "阿里云 OSS 配置无效：#{invalid.join('、')}" if invalid.any?

      values
    end

    def initialize(env: ENV, credentials: Rails.application.credentials)
      @client = Aliyun::OssClient.new(**self.class.settings(env: env, credentials: credentials))
    end

    def upload(key, io, checksum: nil, content_type: nil, disposition: nil, filename: nil, custom_metadata: {}, **)
      instrument :upload, key: key, checksum: checksum do
        headers = { "content-length" => io.size.to_s, "content-type" => content_type || "application/octet-stream" }
        headers["content-md5"] = checksum if checksum
        headers["content-disposition"] = content_disposition_with(type: disposition, filename: filename) if disposition && filename
        custom_metadata.each { |name, value| headers["x-oss-meta-#{name.to_s.downcase}"] = value.to_s }
        check! @client.request("PUT", key, headers: headers, body: io)
      end
    end

    def download(key, &block)
      instrument(block ? :streaming_download : :download, key: key) do
        response = @client.request("GET", key, &block)
        check!(response)
        response.body.b unless block
      end
    end

    def download_chunk(key, range)
      instrument :download_chunk, key: key, range: range do
        last = range.exclude_end? ? range.end - 1 : range.end
        response = @client.request("GET", key, headers: { "Range" => "bytes=#{range.begin}-#{last}" })
        check!(response)
        response.body.b
      end
    end

    def delete(key)
      instrument :delete, key: key do
        response = @client.request("DELETE", key)
        check!(response) unless response.code == "404"
      end
    end

    def delete_prefixed(prefix)
      instrument :delete_prefixed, prefix: prefix do
        query = { "list-type" => "2", "prefix" => prefix }
        loop do
          response = @client.request("GET", "", query: query)
          check!(response)
          page = Nokogiri::XML(response.body)
          page.remove_namespaces!
          page.xpath("/ListBucketResult/Contents/Key").each { |key| delete(key.text) }
          break unless page.at_xpath("/ListBucketResult/IsTruncated")&.text == "true"

          token = page.at_xpath("/ListBucketResult/NextContinuationToken")&.text
          request_failed! if token.blank? || token == query["continuation-token"]
          query["continuation-token"] = token
        end
      end
    end

    def exist?(key)
      instrument :exist, key: key do |payload|
        response = @client.request("HEAD", key)
        check!(response) unless response.code == "404"
        payload[:exist] = response.code != "404"
      end
    end

    def inspect = "#<#{self.class.name} name=#{name.inspect}>"
    alias_method :to_s, :inspect

    private

    def check!(response)
      return if response.is_a?(Net::HTTPSuccess)
      raise ActiveStorage::FileNotFoundError if response.code == "404"
      if response.code == "400" && response.body&.include?("<Code>BadDigest</Code>")
        raise ActiveStorage::IntegrityError
      end
      request_failed!
    end

    def request_failed!
      raise Aliyun::OssClient::RequestFailed, "阿里云 OSS 请求失败，请稍后重试"
    end
  end
end
