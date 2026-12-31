# frozen_string_literal: true
# strict: true

require "uri"

module SpinReel
  # Single secret-to-placeholder replacement pair used by Scrubber.
  class SecretRule
    attr_reader :needle, :replacement

    def initialize(needle, replacement)
      @needle = needle.b
      @replacement = replacement.b
    end

    def length = @needle.bytesize
  end

  # Scrubs sensitive headers and secret values from recorded requests and responses.
  class Scrubber
    DEFAULT_FILTER_HEADERS = %w[authorization x-api-key cookie set-cookie].freeze
    FILTERED_VALUE = "[FILTERED]"

    attr_reader :filter_headers

    def initialize(filter_headers: DEFAULT_FILTER_HEADERS, filter_sensitive: nil)
      @filter_headers = normalize_filter_headers(filter_headers)
      @rules = build_rules(filter_sensitive)
    end

    def scrub_string(text)
      bytes = scrub_bytes(text.to_s.b)
      utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : bytes
    end

    def scrub_bytes(bytes)
      result = bytes.b
      return result if result.empty? || @rules.empty?

      @rules.each do |raw|
        next unless raw.is_a?(SecretRule)

        result = result.gsub(raw.needle, raw.replacement)
      end
      result
    end

    def scrub_request_headers(headers)
      out = {}
      headers.each do |key, value|
        name = key.to_s.downcase
        out[name] = filtered_header?(name) ? FILTERED_VALUE : scrub_string(value)
      end
      out
    end

    def scrub_response_headers(headers)
      out = {}
      headers.each do |key, values|
        name = key.to_s.downcase
        out[name] = filtered_header?(name) ? values.map { |_v| FILTERED_VALUE } : values.map { |v| scrub_string(v) }
      end
      out
    end

    def filtered_header?(name) = @filter_headers.include?(name.downcase)

    private

    def normalize_filter_headers(raw)
      return [] if raw.nil?
      raise ArgumentError, "filter_headers must be an Array" unless raw.is_a?(Array)

      out = []
      raw.each do |item|
        name = item.to_s.strip.downcase # strict: allow header name may be String or Symbol
        out << name unless name.empty? || out.include?(name)
      end
      out
    end

    def build_rules(raw)
      return [] if raw.nil?
      raise ArgumentError, "filter_sensitive must be a Hash" unless raw.is_a?(Hash)

      rules = []
      raw.each do |placeholder, secret|
        next if secret.nil?

        secret_str = secret.to_s # strict: allow secret values come from user Hash
        next if secret_str.empty?

        append_secret_rules(rules, secret_str, placeholder.to_s) # strict: allow placeholder keys may be String or Symbol
      end
      sort_rules_desc(rules)
    end

    def append_secret_rules(rules, secret_str, placeholder_str)
      rules << SecretRule.new(secret_str, placeholder_str)
      encoded = URI.encode_www_form_component(secret_str)
      rules << SecretRule.new(encoded, placeholder_str) if encoded != secret_str
      nil
    end

    def sort_rules_desc(rules)
      sorted = rules.dup
      idx = 1
      while idx < sorted.length
        current = sorted[idx]
        insert_rule_desc(sorted, idx, current) if current.is_a?(SecretRule)
        idx += 1
      end
      sorted
    end

    def insert_rule_desc(sorted, idx, current)
      pos = idx - 1
      while pos >= 0
        prev = sorted[pos]
        break unless prev.is_a?(SecretRule) && prev.length < current.length

        sorted[pos + 1] = prev
        pos -= 1
      end
      sorted[pos + 1] = current
      nil
    end
  end
end
