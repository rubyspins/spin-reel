# frozen_string_literal: true
# strict: true

require "spin_trap"
require_relative "cassette_store"
require_relative "errors"
require_relative "interaction"
require_relative "matcher"
require_relative "recorder"
require_relative "scrubber"

module SpinReel
  # Thread-safe interaction log tracking playback consumption and recorded appends.
  class CassetteTape
    def initialize
      @lock = Mutex.new
      @interactions = []
      @used = []
      @dirty = false
    end

    def add_loaded(interaction)
      @lock.synchronize do
        @interactions << interaction
        @used << false
      end
      nil
    end

    def claim(scrubbed_req, matcher)
      @lock.synchronize do
        idx = find_matching_index(scrubbed_req, matcher)
        return nil if idx.nil?

        @used[idx] = true
        entry = @interactions[idx]
        entry.is_a?(Interaction) ? entry.response : nil # strict: allow boxed Array[Interaction]
      end
    end

    def append(interaction)
      @lock.synchronize do
        @interactions << interaction
        @used << true
        @dirty = true
      end
      nil
    end

    def dirty? = @lock.synchronize { @dirty }

    def serialized_interactions
      out = []
      @lock.synchronize do
        @interactions.each do |entry|
          out << entry.to_h if entry.is_a?(Interaction) # strict: allow boxed Array[Interaction]
        end
      end
      out
    end

    def remaining_count = @lock.synchronize { @used.count(false) }

    private

    def find_matching_index(scrubbed_req, matcher)
      idx = 0
      while idx < @interactions.length
        unless @used[idx]
          entry = @interactions[idx]
          return idx if entry.is_a?(Interaction) && matcher.matches?(scrubbed_req, entry.request) # strict: allow boxed Array[Interaction]
        end
        idx += 1
      end
      nil
    end
  end

  # Active cassette playback and recording session wired into SpinTrap.
  class Session
    RECORD_MODES = %i[none once new_episodes all].freeze

    attr_reader :path, :record_mode

    def initialize(store:, name:, record:, matcher:, scrubber:)
      @store = store
      @path = store.path_for(name)
      @record_mode = normalize_record_mode(record)
      @matcher = matcher
      @scrubber = scrubber
      existed = store.exist?(@path)
      @can_record = compute_recording_allowed(existed)
      @tape = CassetteTape.new
      @store.load_into(@path, @tape) if existed && @record_mode != :all
      @active = false
    end

    def run
      raise ArgumentError, "use_cassette requires a block" unless block_given?

      was_enabled = SpinTrap.enabled?
      SpinTrap.enable!
      @active = true
      install_hook
      result = yield
      save_if_dirty
      result
    ensure
      @active = false
      SpinTrap.disable! unless was_enabled
    end

    def handle(trap_request)
      scrubbed_req = build_scrubbed_request(trap_request)
      replayed = @record_mode == :all ? nil : @tape.claim(scrubbed_req, @matcher)
      return response_spec(replayed) unless replayed.nil?

      raise UnhandledRequestError, format_unhandled_error(trap_request) unless @can_record

      live_response = Recorder.record(trap_request)
      record_interaction(scrubbed_req, live_response)
      response_spec(live_response)
    end

    private

    def normalize_record_mode(value)
      sym = value.to_s.strip.downcase.to_sym # strict: allow record mode may be Symbol or String
      raise ArgumentError, "unsupported record mode: #{value.inspect}" unless RECORD_MODES.include?(sym)

      sym
    end

    def compute_recording_allowed(existed)
      return true if @record_mode == :all || @record_mode == :new_episodes
      return !existed if @record_mode == :once

      false
    end

    def install_hook
      SpinTrap.stub_request(:any, SpinTrap.prefix("http"))
        .with { |_req| @active }
        .to_return { |req| handle(req) }
      nil
    end

    def build_scrubbed_request(trap_request)
      RecordedRequest.new(
        method: trap_request.method.to_s, # strict: allow SpinTrap::Request#method
        uri: @scrubber.scrub_string(trap_request.uri_string.to_s), # strict: allow SpinTrap::Request#uri_string
        headers: @scrubber.scrub_request_headers(trap_request.headers), # strict: allow SpinTrap::Request#headers
        body: @scrubber.scrub_bytes(trap_request.body.to_s) # strict: allow SpinTrap::Request#body
      )
    end

    def build_scrubbed_response(live_response)
      RecordedResponse.new(
        status: live_response.status,
        reason: live_response.reason,
        headers: @scrubber.scrub_response_headers(live_response.headers),
        body: @scrubber.scrub_bytes(live_response.body)
      )
    end

    def record_interaction(scrubbed_req, live_response)
      scrubbed_res = build_scrubbed_response(live_response)
      @tape.append(Interaction.new(request: scrubbed_req, response: scrubbed_res))
      nil
    end

    def save_if_dirty
      return nil unless @tape.dirty?

      @store.save_hashes(@path, @tape.serialized_interactions)
      nil
    end

    def response_spec(response)
      {
        status: response.status,
        reason: response.reason,
        headers: response.headers,
        body: response.body
      }
    end

    def format_unhandled_error(trap_request)
      "Unhandled HTTP request #{trap_request.signature} for cassette #{@path} " \
        "(record: :#{@record_mode}, remaining interactions: #{@tape.remaining_count})" # strict: allow SpinTrap::Request#signature
    end
  end
end
