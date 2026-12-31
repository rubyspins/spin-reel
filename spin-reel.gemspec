require_relative "lib/spin_reel/version"

Gem::Specification.new do |spec|
  spec.name = "spin-reel"
  spec.version = SpinReel::VERSION
  spec.authors = ["Ruby Spins contributors"]
  spec.summary = "Record HTTP responses to JSON cassettes and replay them in tests over spin-trap."
  spec.description = "HTTP cassette recording and deterministic replay built on spin-trap (vcr equivalent) " \
                     "with JSON cassettes, Base64 binary payloads, and secret scrubbing on CRuby and Spinel."
  spec.license = "MIT"
  spec.homepage = "https://github.com/rubyspins/spin-reel"
  spec.metadata["changelog_uri"] = "https://github.com/rubyspins/spin-reel/blob/main/CHANGELOG.md"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.required_ruby_version = ">= 3.4"

  # Explicit file list works before the first git commit and ships both require spellings.
  spec.files = [
    "CHANGELOG.md",
    "LICENSE",
    "README.md",
    "spin.toml",
    "spin-reel.rb",
    "spin_reel.rb",
    *Dir.glob("lib/**/*.rb", base: __dir__).sort,
    *Dir.glob("sig/**/*.rbs", base: __dir__).sort
  ].uniq
  spec.require_paths = ["lib"]
  spec.add_dependency "spin-trap", ">= 0.1.0", "< 1"
  # rbs -I sig validate checks the signatures in sig/ (bin/verify runs it).
  spec.add_development_dependency "rbs", ">= 3.4", "< 5"
  spec.metadata["rubygems_mfa_required"] = "true"
end
