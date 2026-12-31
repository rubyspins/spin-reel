# frozen_string_literal: true
# strict: true

require "json"
require_relative "errors"

module SpinReel
  # Encoded representation of an HTTP body for JSON cassette serialization.
  class EncodedBody
    attr_reader :data, :encoding

    def initialize(data, encoding)
      @data = data
      @encoding = encoding
    end
  end

  # Converts raw HTTP body bytes between UTF-8 text and Base64 cassette payloads.
  module BodyCodec
    UTF8 = "utf-8"
    BASE64 = "base64"
    NUL_BYTE = "\x00".b.freeze

    def self.encode(bytes)
      raw = bytes.b
      return EncodedBody.new("", UTF8) if raw.empty?

      utf8 = raw.dup.force_encoding(Encoding::UTF_8)
      return EncodedBody.new(utf8, UTF8) if utf8.valid_encoding? && !raw.include?(NUL_BYTE)

      EncodedBody.new([raw].pack("m0"), BASE64)
    end

    def self.decode(data, encoding)
      raise CassetteFormatError, "body must be a String" unless data.is_a?(String)
      raise CassetteFormatError, "body_encoding must be a String" unless encoding.is_a?(String)

      if encoding == UTF8
        data.b
      elsif encoding == BASE64
        decode_base64(data)
      else
        raise CassetteFormatError, "unsupported body_encoding: #{encoding.inspect}"
      end
    end

    def self.decode_base64(data)
      return "".b if data.empty?
      raise CassetteFormatError, "invalid base64 body" unless (data.bytesize % 4) == 0

      decoded = data.unpack1("m0").to_s # strict: allow String#unpack1("m0") returns String
      raise CassetteFormatError, "invalid base64 body" unless [decoded].pack("m0") == data

      decoded.b
    end
    private_class_method :decode_base64
  end

  # Recorded HTTP request stored inside a cassette interaction.
  class RecordedRequest
    attr_reader :method, :uri, :headers, :body

    def initialize(method:, uri:, headers:, body:)
      @method = method.to_s.downcase
      @uri = uri.to_s
      @headers = normalize_headers(headers)
      @body = body.b
    end

    def to_h
      encoded = BodyCodec.encode(@body)
      {
        "method" => @method,
        "uri" => @uri,
        "headers" => sorted_headers(@headers),
        "body" => encoded.data,
        "body_encoding" => encoded.encoding
      }
    end

    def self.from_h(raw)
      raise CassetteFormatError, "interaction request must be a JSON object" unless raw.is_a?(Hash)

      method = raw["method"]
      uri = raw["uri"]
      headers = raw["headers"]
      raise CassetteFormatError, "request method must be a String" unless method.is_a?(String)
      raise CassetteFormatError, "request uri must be a String" unless uri.is_a?(String)
      raise CassetteFormatError, "request headers must be a JSON object" unless headers.is_a?(Hash)

      method_str = method.to_s # strict: allow validated JSON String
      uri_str = uri.to_s # strict: allow validated JSON String
      raise CassetteFormatError, "request method must be a String" if method_str.empty?
      raise CassetteFormatError, "request uri must be a String" if uri_str.empty?

      body = BodyCodec.decode(raw["body"], raw["body_encoding"])
      new(method: method_str, uri: uri_str, headers: parse_headers(headers), body:)
    end

    def self.parse_headers(raw)
      out = {}
      raw.each do |key, value|
        raise CassetteFormatError, "request header #{key.inspect} must be a String" unless value.is_a?(String)

        out[key.to_s.downcase] = value.to_s # strict: allow JSON hash key
      end
      out
    end
    private_class_method :parse_headers

    private

    def normalize_headers(raw)
      out = {}
      raw.each { |key, value| out[key.to_s.downcase] = value.to_s }
      out
    end

    def sorted_headers(raw)
      out = {}
      raw.keys.sort.each do |key|
        val = raw[key]
        out[key] = val unless val.nil?
      end
      out
    end
  end

  # Recorded HTTP response stored inside a cassette interaction.
  class RecordedResponse
    attr_reader :status, :reason, :headers, :body

    def initialize(status:, reason:, headers:, body:)
      @status = status
      @reason = reason
      @headers = normalize_headers(headers)
      @body = body.b
    end

    def to_h
      encoded = BodyCodec.encode(@body)
      {
        "status" => @status,
        "reason" => @reason,
        "headers" => sorted_headers(@headers),
        "body" => encoded.data,
        "body_encoding" => encoded.encoding
      }
    end

    def self.from_h(raw)
      raise CassetteFormatError, "interaction response must be a JSON object" unless raw.is_a?(Hash)

      status = raw["status"]
      reason = raw["reason"]
      headers = raw["headers"]
      raise CassetteFormatError, "response status must be an Integer" unless status.is_a?(Integer)
      raise CassetteFormatError, "response reason must be a String" unless reason.is_a?(String)
      raise CassetteFormatError, "response headers must be a JSON object" unless headers.is_a?(Hash)

      body = BodyCodec.decode(raw["body"], raw["body_encoding"])
      status_int = status.to_i # strict: allow validated JSON Integer
      reason_str = reason.to_s # strict: allow validated JSON String
      new(status: status_int, reason: reason_str, headers: parse_headers(headers), body:)
    end

    def self.parse_headers(raw)
      out = {}
      raw.each do |key, value|
        out[key.to_s.downcase] = parse_header_values(key.to_s, value) # strict: allow JSON hash key
      end
      out
    end
    private_class_method :parse_headers

    def self.parse_header_values(key, value)
      if value.is_a?(Array)
        out = []
        value.each do |item|
          raise CassetteFormatError, "response header #{key.inspect} values must be Strings" unless item.is_a?(String)

          out << item.to_s
        end
        out
      elsif value.is_a?(String)
        [value.to_s]
      else
        raise CassetteFormatError, "response header #{key.inspect} must be an Array of Strings"
      end
    end
    private_class_method :parse_header_values

    private

    def normalize_headers(raw)
      out = {}
      raw.each do |key, values|
        out[key.to_s.downcase] = values.map(&:to_s) # strict: allow Hash[String, Array[String]] values
      end
      out
    end

    def sorted_headers(raw)
      out = {}
      raw.keys.sort.each do |key|
        vals = raw[key]
        out[key] = vals unless vals.nil? # strict: allow Hash[String, Array[String]] value
      end
      out
    end
  end

  # Single request/response exchange in a cassette.
  class Interaction
    attr_reader :request, :response

    def initialize(request:, response:)
      @request = request
      @response = response
    end

    def to_h
      {
        "request" => @request.to_h,
        "response" => @response.to_h
      }
    end

    def self.from_h(raw)
      raise CassetteFormatError, "interaction must be a JSON object" unless raw.is_a?(Hash)

      req = RecordedRequest.from_h(raw["request"])
      res = RecordedResponse.from_h(raw["response"])
      new(request: req, response: res)
    end
  end
end
