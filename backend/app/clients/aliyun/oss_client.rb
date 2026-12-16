require "net/http"

module Aliyun
  class OssClient
    class RequestFailed < ActiveStorage::Error; end

    ALGORITHM = "OSS4-HMAC-SHA256"
    UNSIGNED_PAYLOAD = "UNSIGNED-PAYLOAD"

    def initialize(bucket:, region:, access_key_id:, access_key_secret:)
      @bucket, @region = bucket, region
      @access_key_id, @access_key_secret = access_key_id, access_key_secret
      @host = "#{bucket}.oss-#{region}.aliyuncs.com"
    end

    def inspect = "#<#{self.class.name}>"
    alias_method :to_s, :inspect

    def request(method, key, query: {}, headers: {}, body: nil)
      path = "/#{key.split("/", -1).map { |part| escape(part) }.join("/")}"
      query_string = query.map { |name, value| [ escape(name), escape(value) ] }.sort.map { |pair| pair.join("=") }.join("&")
      target = query_string.empty? ? path : "#{path}?#{query_string}"
      headers = headers.merge("x-oss-date" => Time.now.utc.strftime("%Y%m%dT%H%M%SZ"),
        "x-oss-content-sha256" => UNSIGNED_PAYLOAD)
      request = Net::HTTPGenericRequest.new(method, !body.nil?, method != "HEAD", target,
        headers.merge("Authorization" => authorization(method, path, query_string, headers), "Accept-Encoding" => "identity"))
      request.body_stream = body if body

      Net::HTTP.start(@host, 443, use_ssl: true, open_timeout: 3, read_timeout: 12, write_timeout: 12, max_retries: 0) do |http|
        http.request(request) do |response|
          if block_given? && response.is_a?(Net::HTTPSuccess)
            response.read_body { |chunk| yield chunk }
          else
            response.read_body
          end
        end
      end
    rescue IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError, Timeout::Error, Net::HTTPBadResponse, Net::ProtocolError
      raise RequestFailed, "阿里云 OSS 请求失败，请稍后重试", cause: nil
    end

    private

    def escape(value)
      URI.encode_www_form_component(value).gsub("+", "%20").gsub("*", "%2A").gsub("%7E", "~")
    end

    # OSS V4 signs the bucket in the canonical path even when it is part of the request host.
    def authorization(method, path, query, headers)
      timestamp = headers.fetch("x-oss-date")
      scope = [ timestamp.first(8), @region, "oss", "aliyun_v4_request" ]
      additional = %w[content-disposition content-length].select { |name| headers.key?(name) }
      signed = headers.select { |name, _| name.start_with?("x-oss-") || (%w[content-md5 content-type] + additional).include?(name) }
      canonical_headers = signed.sort.map { |name, value| "#{name}:#{value.strip}\n" }.join
      canonical = [ method, "/#{@bucket}#{path}", query, canonical_headers, additional.join(";"), UNSIGNED_PAYLOAD ].join("\n")
      to_sign = [ ALGORITHM, timestamp, scope.join("/"), Digest::SHA256.hexdigest(canonical) ].join("\n")
      signing_key = scope.reduce("aliyun_v4#{@access_key_secret}") { |key, part| OpenSSL::HMAC.digest("SHA256", key, part) }
      signature = OpenSSL::HMAC.hexdigest("SHA256", signing_key, to_sign)
      fields = [ "Credential=#{@access_key_id}/#{scope.join('/')}" ]
      fields << "AdditionalHeaders=#{additional.join(';')}" if additional.any?
      "#{ALGORITHM} #{(fields << "Signature=#{signature}").join(',')}"
    end
  end
end
