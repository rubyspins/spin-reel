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

    def load(path)
      raw = parse_json(File.read(path), path)
      raise CassetteFormatError, "cassette #{path} must be a JSON object" unless raw.is_a?(Hash)

      format = raw["format"]
      raise CassetteFormatError, "unsupported cassette format #{format.inspect} in #{path}" unless format == FORMAT_VERSION

      list = raw["interactions"]
      raise CassetteFormatError, "cassette #{path} interactions must be an Array" unless list.is_a?(Array)

      list.map { |entry| Interaction.from_h(entry) }
    end

    def save(path, interactions)
      FileUtils.mkdir_p(File.dirname(path))
      serialized = []
      interactions.each do |entry|
        serialized << entry.to_h if entry.is_a?(Interaction)
      end
      payload = {
        "format" => FORMAT_VERSION,
        "interactions" => serialized
      }
      File.write(path, "#{JSON.pretty_generate(payload)}\n")
      path
    end

    private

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
