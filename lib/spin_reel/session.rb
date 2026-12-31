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

    def nearest_mismatch_detail(scrubbed_req, matcher) = @lock.synchronize { build_nearest_mismatch(scrubbed_req, matcher) }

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

    def build_nearest_mismatch(scrubbed_req, matcher)
      best_req = nil
      best_reasons = []
      @interactions.length.times do |idx|
        req = unused_request_at(idx)
        next if req.nil?

        reasons = matcher.mismatch_reasons(scrubbed_req, req)
        if best_req.nil? || reasons.length < best_reasons.length
          best_req = req
          best_reasons = reasons
        end
      end
      best_req.nil? ? nil : format_nearest_mismatch(best_req, best_reasons)
    end

    def unused_request_at(idx)
      return nil if @used[idx]

      entry = @interactions[idx]
      entry.is_a?(Interaction) ? entry.request : nil # strict: allow boxed Array[Interaction]
    end

    def format_nearest_mismatch(req, reasons)
      lines = ["Nearest unused interaction: #{req.method.upcase} #{req.uri}"]
      reasons.each { |reason| lines << "  - #{reason}" }
      lines.join("\n")
    end
  end

  # Coordinates a single reusable SpinTrap dispatcher stub and thread-scoped session stacks.
  class Dispatcher
    PROBE_URI = "http://spin-reel.probe.invalid/"

    def initialize
      @lock = Mutex.new
      @thread_ids = []
      @sessions = []
      @was_enabled = true
      @hook_lock = Mutex.new
      @stub = nil
      @probing_thread = 0
    end

    def push(session)
      tid = Thread.current.object_id
      @lock.synchronize do
        @was_enabled = SpinTrap.enabled? if @sessions.empty?
        SpinTrap.enable!
        @thread_ids << tid
        @sessions << session
      end
      ensure_hook_installed
      nil
    end

    # SpinTrap goes back to how it was only after the last cassette: threads share it.
    def pop(session)
      @lock.synchronize do
        idx = @sessions.rindex { |entry| entry.equal?(session) } # strict: allow boxed Array[Session]
        next if idx.nil?

        @thread_ids.delete_at(idx)
        @sessions.delete_at(idx)
        SpinTrap.disable! if @sessions.empty? && !@was_enabled
      end
      nil
    end

    def current_session
      tid = Thread.current.object_id
      @lock.synchronize { find_thread_session(tid) || last_session }
    end

    def active_for_request? = @probing_thread == Thread.current.object_id || !current_session.nil?

    def dispatch(trap_request)
      session = current_session
      raise Error, "no active SpinReel session" if session.nil?

      session.handle(trap_request)
    end

    private

    def find_thread_session(tid)
      idx = @thread_ids.length - 1
      while idx >= 0
        if @thread_ids[idx] == tid
          entry = @sessions[idx]
          return entry if entry.is_a?(Session) # strict: allow boxed Array[Session]
        end
        idx -= 1
      end
      nil
    end

    def last_session
      entry = @sessions[-1]
      entry.is_a?(Session) ? entry : nil # strict: allow boxed Array[Session]
    end

    def ensure_hook_installed
      @hook_lock.synchronize do
        next if hook_is_topmost?

        @stub = SpinTrap.stub_request(:any, SpinTrap.prefix("http"))
          .with { |_req| active_for_request? }
          .to_return { |req| dispatch(req) }
      end
      nil
    end

    def hook_is_topmost?
      return false if @stub.nil?

      @probing_thread = Thread.current.object_id
      matched = SpinTrap.registry.match_stub(SpinTrap::Request.new(method: :get, uri: PROBE_URI))
      matched.equal?(@stub)
    ensure
      @probing_thread = 0
    end
  end

  # Active cassette playback and recording session wired into SpinTrap.
  class Session
    RECORD_MODES = %i[none once new_episodes all].freeze
    DISPATCHER = Dispatcher.new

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
    end

    def run
      raise ArgumentError, "use_cassette requires a block" unless block_given?

      DISPATCHER.push(self)
      result = yield
      save_if_dirty
      result
    ensure
      DISPATCHER.pop(self)
    end

    def handle(trap_request)
      scrubbed_req = build_scrubbed_request(trap_request)
      replayed = @record_mode == :all ? nil : @tape.claim(scrubbed_req, @matcher)
      return response_spec(replayed) unless replayed.nil?

      raise UnhandledRequestError, format_unhandled_error(scrubbed_req) unless @can_record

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

    def format_unhandled_error(scrubbed_req)
      header = "Unhandled HTTP request #{scrubbed_req.method.upcase} #{scrubbed_req.uri} for cassette #{@path} " \
               "(record: :#{@record_mode}, remaining interactions: #{@tape.remaining_count})"
      detail = @tape.nearest_mismatch_detail(scrubbed_req, @matcher)
      detail.nil? ? header : "#{header}\n#{detail}"
    end
  end
end
