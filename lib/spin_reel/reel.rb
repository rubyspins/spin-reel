# frozen_string_literal: true
# strict: true

require_relative "cassette_store"
require_relative "matcher"
require_relative "scrubber"
require_relative "session"

module SpinReel
  # Configured cassette recorder/replayer bound to a cassette directory.
  class Reel
    attr_reader :cassette_dir, :record_mode, :match_requests_on, :filter_headers

    def initialize(
      cassette_dir:,
      record: :none,
      match_requests_on: Matcher::DEFAULT,
      filter_headers: Scrubber::DEFAULT_FILTER_HEADERS,
      filter_sensitive: nil
    )
      @store = CassetteStore.new(cassette_dir)
      @cassette_dir = @store.cassette_dir
      @record_mode = validate_record_mode(record)
      @default_matcher = Matcher.new(match_requests_on)
      @match_requests_on = @default_matcher.criteria
      @default_scrubber = Scrubber.new(filter_headers:, filter_sensitive:)
      @filter_headers = @default_scrubber.filter_headers
      @filter_sensitive = filter_sensitive
    end

    def cassette_path(name) = @store.path_for(name)

    def use_cassette(name, record: nil, match_requests_on: nil, filter_headers: nil, filter_sensitive: nil, &block)
      raise ArgumentError, "use_cassette requires a block" unless block_given?

      effective_record = record.nil? ? @record_mode : record
      effective_matcher = match_requests_on.nil? ? @default_matcher : Matcher.new(match_requests_on)
      effective_scrubber = resolve_scrubber(filter_headers, filter_sensitive)
      session = Session.new(
        store: @store,
        name:,
        record: effective_record,
        matcher: effective_matcher,
        scrubber: effective_scrubber
      )
      session.run(&block)
    end

    private

    def validate_record_mode(value)
      sym = value.to_s.strip.downcase.to_sym # strict: allow record mode may be Symbol or String
      raise ArgumentError, "unsupported record mode: #{value.inspect}" unless Session::RECORD_MODES.include?(sym)

      sym
    end

    def resolve_scrubber(filter_headers, filter_sensitive)
      return @default_scrubber if filter_headers.nil? && filter_sensitive.nil?

      Scrubber.new(
        filter_headers: filter_headers.nil? ? @filter_headers : filter_headers,
        filter_sensitive: filter_sensitive.nil? ? @filter_sensitive : filter_sensitive
      )
    end
  end
end
