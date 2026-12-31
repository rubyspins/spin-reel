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
      @lock = Mutex.new
      @existing_file = store.exist?(@path)
      @interactions = load_initial_interactions
      @used = Array.new(@interactions.length, false)
      @dirty = false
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
      replayed = claim_matching_response(scrubbed_req)
      return response_spec(replayed) unless replayed.nil?

      raise UnhandledRequestError, format_unhandled_error(trap_request) unless recording_allowed?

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

    def load_initial_interactions
      return [] if @record_mode == :all || !@existing_file

      @store.load(@path)
    end

    def install_hook
      SpinTrap.stub_request(:any, SpinTrap.prefix(""))
        .with { |_req| @active }
        .to_return { |req| handle(req) }
      nil
    end

    def recording_allowed?
      return true if @record_mode == :all || @record_mode == :new_episodes
      return !@existing_file if @record_mode == :once

      false
    end

    def build_scrubbed_request(trap_request)
      RecordedRequest.new(
        method: trap_request.method.to_s,
        uri: @scrubber.scrub_string(trap_request.uri_string),
        headers: @scrubber.scrub_request_headers(trap_request.headers),
        body: @scrubber.scrub_bytes(trap_request.body)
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

    def claim_matching_response(scrubbed_req)
      return nil if @record_mode == :all

      @lock.synchronize do
        idx = find_matching_index(scrubbed_req)
        return nil if idx.nil?

        @used[idx] = true
        entry = @interactions[idx]
        entry.is_a?(Interaction) ? entry.response : nil
      end
    end

    def find_matching_index(scrubbed_req)
      idx = 0
      while idx < @interactions.length
        unless @used[idx]
          entry = @interactions[idx]
          return idx if entry.is_a?(Interaction) && @matcher.matches?(scrubbed_req, entry.request)
        end
        idx += 1
      end
      nil
    end

    def record_interaction(scrubbed_req, live_response)
      scrubbed_res = build_scrubbed_response(live_response)
      interaction = Interaction.new(request: scrubbed_req, response: scrubbed_res)
      @lock.synchronize do
        @interactions << interaction
        @used << true
        @dirty = true
      end
      nil
    end

    def save_if_dirty
      snapshot = @lock.synchronize { @dirty ? @interactions.dup : nil }
      @store.save(@path, snapshot) unless snapshot.nil?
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
      remaining = @lock.synchronize { @used.count(false) }
      "Unhandled HTTP request #{trap_request.signature} for cassette #{@path} " \
        "(record: :#{@record_mode}, remaining interactions: #{remaining})"
    end
  end
end
