# SpinReel

Record HTTP responses to JSON cassettes and replay them in tests over `spin-trap` (a `vcr` equivalent for CRuby and Spinel).

## Install

```ruby
# Gemfile
gem "spin-reel", group: :test
```

```toml
# spin.toml
[dependencies]
spin-reel = { git = "https://github.com/rubyspins/spin-reel.git", ref = "v0.1.0" }
```

## Usage

```ruby
require "spin_reel"

reel = SpinReel.new(
  cassette_dir: "test/cassettes",
  record: :none, # :none | :once | :new_episodes | :all
  filter_headers: %w[authorization x-api-key cookie set-cookie],
  filter_sensitive: { "<STRIPE_KEY>" => ENV["STRIPE_KEY"] }
)

reel.use_cassette("stripe/create_charge", match_requests_on: %i[method uri body]) do
  response = StripeClient.create_charge(amount: 500)
  raise unless response.code == "200"
end
```

## Record modes

- `:none` (default) — replay only; raises `SpinReel::UnhandledRequestError` on any unrecorded request.
- `:once` — record if the cassette file does not exist yet; replay only once it exists.
- `:new_episodes` — replay matching interactions and record any unmatched requests to the cassette.
- `:all` — re-record every request and overwrite the cassette on block completion.

A cassette is saved when its block ends normally, not after an error, `break` or `return`. A thread started inside the block uses the latest open cassette.

## Request matchers

Pass `match_requests_on:` to `SpinReel.new` or `use_cassette` with any combination of:

`:method`, `:uri`, `:host`, `:path`, `:query` (order-insensitive), `:headers`, `:body`.

Default: `%i[method uri]`.

## Cassette format and scrubbing

Cassettes are stored as deterministic, pretty-printed JSON (`"format": "spin-reel/1"`) with sorted header keys. Valid UTF-8 bodies are stored inline; binary or non-UTF-8 payloads are Base64-encoded (`"body_encoding": "base64"`).

`filter_headers` replaces matching request and response header values with `"[FILTERED]"` (defaults to `authorization`, `x-api-key`, `cookie`, `set-cookie`). `filter_sensitive` replaces each non-empty secret, also when it is form-, percent- or JSON-escaped, in URIs, headers, bodies and error messages. A replayed response has the placeholder, not the secret. Other encodings, such as Base64, are not found: check a new cassette before you commit it.

## Not supported

YAML cassettes, ERB template evaluation, RSpec metadata auto-injection, and non-`spin-trap` HTTP adapters.

## Verify

```sh
./bin/verify --index
./bin/lint
./bin/strict
```
