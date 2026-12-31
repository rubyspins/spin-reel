# frozen_string_literal: true
# strict: true

require "uri"
require_relative "interaction"

module SpinReel
  # Parsed HTTP URI parts extracted without failing on placeholder characters like <TOKEN>.
  class ParsedUri
    attr_reader :host, :path, :query

    def initialize(host:, path:, query:)
      @host = host
      @path = path
      @query = query
    end

    def self.parse(uri_string)
      without_fragment = strip_fragment(uri_string)
      q_idx = without_fragment.index("?")
      base = q_idx.nil? ? without_fragment : without_fragment[0, q_idx].to_s
      query = q_idx.nil? ? "" : without_fragment[(q_idx + 1)..].to_s
      authority_and_path = strip_scheme(base)
      slash_idx = authority_and_path.index("/")
      authority = slash_idx.nil? ? authority_and_path : authority_and_path[0, slash_idx].to_s
      raw_path = slash_idx.nil? ? "/" : authority_and_path[slash_idx..].to_s
      path = raw_path.empty? ? "/" : raw_path
      new(host: extract_host(authority), path:, query:)
    end

    def self.strip_fragment(uri_string)
      idx = uri_string.index("#")
      idx.nil? ? uri_string : uri_string[0, idx].to_s
    end
    private_class_method :strip_fragment

    def self.strip_scheme(base)
      idx = base.index("://")
      idx.nil? ? base : base[(idx + 3)..].to_s
    end
    private_class_method :strip_scheme

    def self.extract_host(authority)
      at_idx = authority.rindex("@")
      host_port = at_idx.nil? ? authority : authority[(at_idx + 1)..].to_s
      if host_port.start_with?("[")
        close_idx = host_port.index("]")
        return close_idx.nil? ? host_port.downcase : host_port[1, close_idx - 1].to_s.downcase
      end

      colon_idx = host_port.index(":")
      (colon_idx.nil? ? host_port : host_port[0, colon_idx].to_s).downcase
    end
    private_class_method :extract_host
  end

  # Matches incoming scrubbed requests against recorded cassette requests.
  class Matcher
    SUPPORTED = %i[method uri host path query headers body].freeze
    DEFAULT = %i[method uri].freeze

    attr_reader :criteria

    def initialize(criteria = DEFAULT) = @criteria = normalize_criteria(criteria)

    def matches?(actual, recorded) = @criteria.all? { |criterion| criterion_matches?(criterion, actual, recorded) }

    private

    def normalize_criteria(raw)
      raise ArgumentError, "match_requests_on must be an Array" unless raw.is_a?(Array)
      raise ArgumentError, "match_requests_on must not be empty" if raw.empty?

      out = []
      raw.each do |item|
        sym = item.to_s.strip.downcase.to_sym # strict: allow matcher name may be Symbol or String
        raise ArgumentError, "unsupported request matcher: #{item.inspect}" unless SUPPORTED.include?(sym)

        out << sym unless out.include?(sym)
      end
      out
    end

    def criterion_matches?(criterion, actual, recorded)
      case criterion
      when :method then actual.method == recorded.method
      when :uri then actual.uri == recorded.uri
      when :headers then actual.headers == recorded.headers
      when :body then actual.body == recorded.body
      else uri_part_matches?(criterion, actual.uri, recorded.uri)
      end
    end

    def uri_part_matches?(criterion, actual_uri, recorded_uri)
      case criterion
      when :host then ParsedUri.parse(actual_uri).host == ParsedUri.parse(recorded_uri).host
      when :path then ParsedUri.parse(actual_uri).path == ParsedUri.parse(recorded_uri).path
      when :query then normalized_query(actual_uri) == normalized_query(recorded_uri)
      else false
      end
    end

    def normalized_query(uri_string)
      raw_query = ParsedUri.parse(uri_string).query
      return [] if raw_query.empty?

      pairs = decode_query(raw_query)
      pairs.map { |pair| "#{pair[0]}\x00#{pair[1]}" }.sort
    end

    def decode_query(raw_query)
      URI.decode_www_form(raw_query)
    rescue ArgumentError
      raw_query.split("&").map do |part|
        eq = part.index("=")
        eq.nil? ? [part, ""] : [part[0, eq].to_s, part[(eq + 1)..].to_s]
      end
    end
  end
end
