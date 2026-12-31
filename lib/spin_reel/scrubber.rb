# strict: true

require "json"
require "uri"

module SpinReel
  # Scrubs sensitive headers and secret values from recorded requests and responses.
  class Scrubber
    DEFAULT_FILTER_HEADERS = %w[authorization x-api-key cookie set-cookie].freeze
    FILTERED_VALUE = "[FILTERED]"

    attr_reader :filter_headers

    def initialize(filter_headers: DEFAULT_FILTER_HEADERS, filter_sensitive: nil)
      @filter_headers = normalize_filter_headers(filter_headers)
      @needles = []
      @replacements = []
      populate_rules(filter_sensitive)
    end

    def scrub_string(text)
      bytes = scrub_bytes(text.to_s.b)
      utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : bytes
    end

    def scrub_bytes(bytes)
      result = bytes.b
      return result if result.empty? || @needles.empty?

      idx = 0
      while idx < @needles.length
        result = result.gsub(@needles[idx], @replacements[idx])
        idx += 1
      end
      result
    end

    def scrub_request_headers(headers)
      out = {}
      return out unless headers.is_a?(Hash)

      headers.each do |key, value|
        name = key.to_s.downcase # strict: allow request header key
        out[name] = filtered_header?(name) ? FILTERED_VALUE : scrub_string(value.to_s) # strict: allow request header value
      end
      out
    end

    def scrub_response_headers(headers)
      out = {}
      headers.each do |key, values|
        name = key.to_s.downcase
        out[name] = scrub_header_values(name, values)
      end
      out
    end

    def filtered_header?(name) = @filter_headers.include?(name.downcase)

    private

    def scrub_header_values(name, values)
      filtered = filtered_header?(name)
      values.map { |val| filtered ? FILTERED_VALUE : scrub_string(val.to_s) } # strict: allow Hash[String, Array[String]] values
    end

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

    def populate_rules(raw)
      return nil if raw.nil?
      raise ArgumentError, "filter_sensitive must be a Hash" unless raw.is_a?(Hash)

      raw.each do |placeholder, secret|
        next if secret.nil?

        secret_str = secret.to_s # strict: allow secret values come from user Hash
        next if secret_str.empty?

        append_secret_rule(secret_str, placeholder.to_s) # strict: allow placeholder keys may be String or Symbol
      end
      sort_rules_desc
      nil
    end

    def append_secret_rule(secret_str, placeholder_str)
      spellings(secret_str).each do |spelling|
        @needles << spelling.b
        @replacements << placeholder_str.b
      end
      nil
    end

    # The secret as it is, in a form or query, in a path, and inside a JSON string.
    def spellings(secret)
      form = URI.encode_www_form_component(secret)
      path = form.gsub("+", "%20")
      json = JSON.generate(secret)
      quoted = json[1, json.length - 2].to_s
      [secret, form, path, lowercase_escapes(form), lowercase_escapes(path), quoted, quoted.split("/", -1).join("\\/")].uniq
    end

    def lowercase_escapes(text) = text.gsub(/%[0-9A-F]{2}/, &:downcase)

    def sort_rules_desc
      idx = 1
      while idx < @needles.length
        insert_rule_desc(idx)
        idx += 1
      end
      nil
    end

    def insert_rule_desc(idx)
      needle = @needles[idx]
      replacement = @replacements[idx]
      pos = idx - 1
      while pos >= 0 && @needles[pos].bytesize < needle.bytesize
        @needles[pos + 1] = @needles[pos]
        @replacements[pos + 1] = @replacements[pos]
        pos -= 1
      end
      @needles[pos + 1] = needle
      @replacements[pos + 1] = replacement
      nil
    end
  end
end
