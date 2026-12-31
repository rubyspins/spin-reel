# frozen_string_literal: true
# strict: true

require "spin_trap"
require_relative "spin_reel/version"
require_relative "spin_reel/errors"
require_relative "spin_reel/scrubber"
require_relative "spin_reel/interaction"
require_relative "spin_reel/cassette_store"
require_relative "spin_reel/matcher"
require_relative "spin_reel/recorder"
require_relative "spin_reel/session"
require_relative "spin_reel/reel"

# Record HTTP responses to JSON cassettes and replay them in tests over spin-trap.
module SpinReel
  def self.new(
    cassette_dir:,
    record: :none,
    match_requests_on: Matcher::DEFAULT,
    filter_headers: Scrubber::DEFAULT_FILTER_HEADERS,
    filter_sensitive: nil
  )
    Reel.new(cassette_dir:, record:, match_requests_on:, filter_headers:, filter_sensitive:)
  end
end
