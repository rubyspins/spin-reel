# Changelog

## 0.1.0 - Unreleased

- Initial release: HTTP cassette recording and deterministic replay built on `spin-trap` (`vcr` equivalent) for CRuby and Spinel.
- Deterministic JSON cassette format (`spin-reel/1`) with UTF-8 inline bodies and Base64 binary payloads.
- Record modes `:none`, `:once`, `:new_episodes`, and `:all`, plus ordered multi-interaction replay.
- Secret redaction via `filter_headers` and `filter_sensitive` across URIs, query parameters, headers, and bodies.
- Configurable request matchers: `:method`, `:uri`, `:host`, `:path`, `:query`, `:headers`, and `:body`.
