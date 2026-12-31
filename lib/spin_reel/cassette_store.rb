# frozen_string_literal: true
# strict: true

require "fileutils"
require "json"
require_relative "errors"
require_relative "interaction"

module SpinReel
  # Reads and writes deterministic JSON cassette files inside a cassette directory.
  class CassetteStore
    FORMAT_VERSION = "spin-reel/1"

    attr_reader :cassette_dir

    def initialize(cassette_dir)
      raise ArgumentError, "cassette_dir must be a non-empty String" unless cassette_dir.is_a?(String) && !cassette_dir.strip.empty?

      @cassette_dir = cassette_dir
    end

    def path_for(name)
      segments = validate_name(name)
      last = segments[-1]
      segments[-1] = "#{last}.json" if last.is_a?(String) && !last.end_with?(".json")
      File.join(@cassette_dir, *segments)
    end

    def exist?(path) = File.file?(path)

    def load_into(path, tape)
      raw = parse_json(File.read(path), path)
      raise CassetteFormatError, "cassette #{path} must be a JSON object" unless raw.is_a?(Hash)

      format = raw["format"]
      format_ok = format.is_a?(String) && format.to_s == FORMAT_VERSION # strict: allow JSON format string
      raise CassetteFormatError, "unsupported cassette format #{format.inspect} in #{path}" unless format_ok

      list = raw["interactions"]
      raise CassetteFormatError, "cassette #{path} interactions must be an Array" unless list.is_a?(Array)

      list.each { |entry| tape.add_loaded(Interaction.from_h(entry)) }
      nil
    end

    def save_hashes(path, serialized)
      FileUtils.mkdir_p(File.dirname(path))
      payload = {
        "format" => FORMAT_VERSION,
        "interactions" => serialized
      }
      atomic_write(path, "#{JSON.pretty_generate(payload)}\n")
      path
    end

    private

    def atomic_write(path, content)
      tmp_path = "#{path}.tmp.#{Process.pid}.#{Thread.current.object_id}"
      File.write(tmp_path, content)
      File.rename(tmp_path, path)
      nil
    rescue StandardError
      File.delete(tmp_path) if tmp_path && File.exist?(tmp_path)
      raise
    end

    def validate_name(name)
      raise ArgumentError, "cassette name must be a non-empty String" unless name.is_a?(String) && !name.strip.empty?
      raise ArgumentError, "cassette name must not contain NUL bytes" if name.include?("\x00")
      raise ArgumentError, "cassette name must not contain backslashes" if name.include?("\\")
      raise ArgumentError, "cassette name must be relative: #{name.inspect}" if name.start_with?("/", "~")

      segments = name.split("/", -1)
      validate_segments(segments, name)
      segments
    end

    def validate_segments(segments, name)
      segments.each do |segment|
        raise ArgumentError, "invalid cassette name: #{name.inspect}" if invalid_segment?(segment)
      end
      nil
    end

    def invalid_segment?(segment) = segment.empty? || segment == "." || segment == ".." || segment.include?(":")

    def parse_json(content, path)
      JSON.parse(content)
    rescue JSON::ParserError => e
      raise CassetteFormatError, "invalid JSON in cassette #{path}: #{e.message}"
    end
  end
end
