# frozen_string_literal: true
# strict: true

require "net/http"
require "spin_trap"
require "uri"
require_relative "errors"
require_relative "interaction"

module SpinReel
  # Executes real outbound Net::HTTP requests while SpinTrap is temporarily paused.
  module Recorder
    RECORD_LOCK = Mutex.new
    SKIP_REQUEST_HEADERS = %w[host content-length transfer-encoding connection].freeze
    SKIP_RESPONSE_HEADERS = %w[transfer-encoding].freeze

    def self.record(trap_request)
      res = perform_unlocked_http(trap_request)
      RecordedResponse.new(
        status: res.code.to_i,
        reason: (res.message || "").to_s,
        headers: extract_response_headers(res),
        body: res.body.to_s.b # strict: allow Net::HTTPResponse#body
      )
    end

    def self.perform_unlocked_http(trap_request)
      RECORD_LOCK.synchronize do
        was_enabled = SpinTrap.enabled?
        SpinTrap.disable!
        begin
          execute_request(trap_request)
        ensure
          SpinTrap.enable! if was_enabled
        end
      end
    end
    private_class_method :perform_unlocked_http

    def self.execute_request(trap_request)
      uri = URI.parse(trap_request.uri_string)
      scheme = uri.scheme.to_s.downcase # strict: allow URI subclass method
      host = uri.host.to_s # strict: allow URI subclass method
      port = uri.port.to_i # strict: allow URI subclass method
      http = Net::HTTP.new(host, port)
      http.use_ssl = (scheme == "https")
      net_req = build_net_request(trap_request, request_target(uri))
      http.start { |conn| conn.request(net_req) }
    end
    private_class_method :execute_request

    def self.request_target(uri)
      path = uri.path.to_s # strict: allow URI subclass method
      path = "/" if path.empty?
      query = uri.query.to_s # strict: allow URI subclass method
      query.empty? ? path : "#{path}?#{query}"
    end
    private_class_method :request_target

    def self.build_net_request(trap_request, target)
      req = instantiate_request(trap_request.method, target)
      trap_request.headers.each do |key, value|
        next if SKIP_REQUEST_HEADERS.include?(key)

        req[key] = value # strict: allow Net::HTTPGenericRequest header writer
      end
      req.body = trap_request.body unless trap_request.body.empty? # strict: allow Net::HTTPGenericRequest body writer
      req
    end
    private_class_method :build_net_request

    def self.instantiate_request(method, target)
      case method
      when :get then Net::HTTP::Get.new(target)
      when :post then Net::HTTP::Post.new(target)
      when :put then Net::HTTP::Put.new(target)
      when :patch then Net::HTTP::Patch.new(target)
      else instantiate_other_request(method, target)
      end
    end
    private_class_method :instantiate_request

    def self.instantiate_other_request(method, target)
      case method
      when :delete then Net::HTTP::Delete.new(target)
      when :head then Net::HTTP::Head.new(target)
      when :options then Net::HTTP::Options.new(target)
      when :trace then Net::HTTP::Trace.new(target)
      else raise Error, "unsupported HTTP method for recording: #{method.inspect}"
      end
    end
    private_class_method :instantiate_other_request

    def self.extract_response_headers(res)
      out = {}
      raw = res.to_hash # strict: allow Net::HTTPResponse#to_hash returns Hash[String, Array[String]]
      raw.each do |key, values|
        name = key.to_s.downcase
        next if SKIP_RESPONSE_HEADERS.include?(name)

        out[name] = normalize_header_list(values)
      end
      out
    end
    private_class_method :extract_response_headers

    def self.normalize_header_list(values)
      return [values.to_s] unless values.is_a?(Array) # strict: allow header value list

      values.map(&:to_s)
    end
    private_class_method :normalize_header_list
  end
end
