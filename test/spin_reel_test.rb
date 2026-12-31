require "spin_reel"
require "fileutils"
require "json"
require "net/http"
require "socket"
require "tmpdir"

puts "version=#{SpinReel::VERSION}"

def refusal
  yield
  "missed"
rescue StandardError => e
  "#{e.class}: #{e.message}"
end

def serve_once(responses)
  server = TCPServer.new("127.0.0.1", 0)
  port = server.addr[1]
  thread = Thread.new do
    responses.each do |raw_response|
      sock = server.accept
      length = 0
      while (line = sock.gets)
        break if line.strip.empty?

        length = line.split(":").last.to_i if line.downcase.start_with?("content-length:")
      end
      sock.read(length) if length > 0
      sock.write(raw_response)
      sock.close
    end
  end
  [server, port, thread]
end

# A method each: in one block GCC takes ten minutes to build them.
# 1. Record in :once against a real loopback HTTP server, stop server, replay in :none
def check_record_and_replay(dir)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  jp_body = '{"name":"ルビー","ok":true}'.b
  raw_get = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Tag: alpha\r\nX-Tag: beta\r\n" \
            "Content-Length: #{jp_body.bytesize}\r\nConnection: close\r\n\r\n#{jp_body}"
  post_body = '{"id":"ch_1","amount":500}'.b
  raw_post = "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\n" \
             "Content-Length: #{post_body.bytesize}\r\nConnection: close\r\n\r\n#{post_body}"

  srv1, port1, th1 = serve_once([raw_get, raw_post])
  rec_get = nil
  rec_post = nil
  reel.use_cassette("stripe/charges", record: :once) do
    rec_get = Net::HTTP.get_response(URI("http://127.0.0.1:#{port1}/v1/profile"))
    rec_post = Net::HTTP.post(
      URI("http://127.0.0.1:#{port1}/v1/charges"),
      '{"amount":500}',
      { "Content-Type" => "application/json" }
    )
  end
  th1.join
  srv1.close

  cassette1 = reel.cassette_path("stripe/charges")
  parsed1 = JSON.parse(File.read(cassette1))
  puts "cassette_format=#{parsed1["format"]} count=#{parsed1["interactions"].length}"
  puts "rec_get=#{rec_get.code} #{rec_get.message} tags=#{rec_get.get_fields("x-tag").join(",")} body=#{rec_get.body.dup.force_encoding(Encoding::UTF_8)}"
  puts "rec_post=#{rec_post.code} #{rec_post.message} body=#{rec_post.body}"

  rep_get = nil
  rep_post = nil
  reel.use_cassette("stripe/charges", record: :none, match_requests_on: %i[method uri body]) do
    rep_get = Net::HTTP.get_response(URI("http://127.0.0.1:#{port1}/v1/profile"))
    rep_post = Net::HTTP.post(
      URI("http://127.0.0.1:#{port1}/v1/charges"),
      '{"amount":500}',
      { "Content-Type" => "application/json" }
    )
  end
  puts "replay_same_get=#{rep_get.code == rec_get.code && rep_get.body == rec_get.body && rep_get.get_fields("x-tag") == rec_get.get_fields("x-tag")}"
  puts "replay_same_post=#{rep_post.code == rec_post.code && rep_post.body == rec_post.body}"
  port1
end

# 2. Binary PNG payload round-trips losslessly via Base64 cassette encoding
def check_binary_bodies(dir)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  png_bytes = "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\xff\xfe\x80\x01".b
  raw_png = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: #{png_bytes.bytesize}\r\nConnection: close\r\n\r\n#{png_bytes}"
  srv2, port2, th2 = serve_once([raw_png])
  reel.use_cassette("assets/logo", record: :once) do
    live_png = Net::HTTP.get_response(URI("http://127.0.0.1:#{port2}/logo.png"))
    puts "live_png_match=#{live_png.body.b == png_bytes}"
  end
  th2.join
  srv2.close

  png_doc = JSON.parse(File.read(reel.cassette_path("assets/logo")))
  puts "png_encoding=#{png_doc["interactions"][0]["response"]["body_encoding"]}"
  reel.use_cassette("assets/logo", record: :none) do
    replayed_png = Net::HTTP.get_response(URI("http://127.0.0.1:#{port2}/logo.png"))
    puts "replay_png_match=#{replayed_png.body.b == png_bytes} bytes=#{replayed_png.body.bytesize}"
  end
  port2
end

SECRET = "sk_live_tok+99/x"
ENCODED_SECRET = URI.encode_www_form_component(SECRET)

def scrubbing_reel(dir)
  SpinReel.new(
    cassette_dir: dir,
    record: :none,
    filter_headers: %w[authorization x-api-key cookie set-cookie],
    filter_sensitive: { "<STRIPE_KEY>" => SECRET, "<NIL_KEY>" => nil, "<EMPTY_KEY>" => "" }
  )
end

# 3. filter_headers and filter_sensitive scrub URI, query, headers, and bodies before disk write
def check_scrubbing(dir)
  secret = SECRET
  encoded_secret = ENCODED_SECRET
  secret_body = "{\"echo\":\"#{secret}\",\"ok\":true}".b
  raw_secret = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nSet-Cookie: sid=cookie_secret_42\r\n" \
               "X-Echo: #{secret}\r\nContent-Length: #{secret_body.bytesize}\r\nConnection: close\r\n\r\n#{secret_body}"
  srv3, port3, th3 = serve_once([raw_secret])

  scrubbed_reel = scrubbing_reel(dir)

  live_secret_res = nil
  scrubbed_reel.use_cassette("stripe/secret_call", record: :once) do
    live_secret_res = Net::HTTP.post(
      URI("http://127.0.0.1:#{port3}/v1/secret?key=#{encoded_secret}&mode=live"),
      "{\"key\":\"#{secret}\"}",
      {
        "Authorization" => "Bearer #{secret}",
        "X-Api-Key" => "raw_api_key_77",
        "Content-Type" => "application/json"
      }
    )
  end
  th3.join
  srv3.close

  raw_disk = File.read(scrubbed_reel.cassette_path("stripe/secret_call"))
  puts "live_has_secret=#{live_secret_res.body.include?(secret)}"
  puts "disk_leaks_secret=#{raw_disk.include?(secret) || raw_disk.include?(encoded_secret) || raw_disk.include?("raw_api_key_77") || raw_disk.include?("cookie_secret_42")}"
  puts "disk_has_placeholders=#{raw_disk.include?("<STRIPE_KEY>") && raw_disk.include?("[FILTERED]")}"

  scrubbed_reel.use_cassette("stripe/secret_call", record: :none, match_requests_on: %i[method uri headers body]) do
    replayed_secret = Net::HTTP.post(
      URI("http://127.0.0.1:#{port3}/v1/secret?key=#{encoded_secret}&mode=live"),
      "{\"key\":\"#{secret}\"}",
      {
        "Authorization" => "Bearer different_ci_token",
        "X-Api-Key" => "different_ci_key",
        "Content-Type" => "application/json"
      }
    )
    puts "replay_scrubbed_body=#{replayed_secret.body}"
    puts "replay_scrubbed_cookie=#{replayed_secret["set-cookie"]}"
    puts "replay_scrubbed_echo=#{replayed_secret["x-echo"]}"
  end
  port3
end

# 4. Unhandled request in :none and existing :once raises UnhandledRequestError naming path and signature
def check_unhandled_requests(dir)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  begin
    reel.use_cassette("missing/unrecorded", record: :none) do
      Net::HTTP.get(URI("http://example.test/not-recorded"))
    end
    puts "unhandled_none=missed"
  rescue SpinReel::UnhandledRequestError => e
    has_sig = e.message.include?("GET http://example.test/not-recorded")
    has_path = e.message.include?("missing/unrecorded.json")
    puts "unhandled_none=#{e.class} sig=#{has_sig} path=#{has_path}"
  end

  begin
    reel.use_cassette("stripe/charges", record: :once) do
      Net::HTTP.get(URI("http://example.test/extra"))
    end
    puts "unhandled_once_existing=missed"
  rescue SpinReel::UnhandledRequestError => e
    puts "unhandled_once_existing=#{e.class} sig=#{e.message.include?("GET http://example.test/extra")}"
  end
end

# 5. Multiple interactions in one cassette replay in order
def check_order(dir)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  poll_resps = %w[pending running done].map do |state|
    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: #{state.bytesize}\r\nConnection: close\r\n\r\n#{state}"
  end
  srv5, port5, th5 = serve_once(poll_resps)
  reel.use_cassette("jobs/poll", record: :once) do
    3.times { Net::HTTP.get(URI("http://127.0.0.1:#{port5}/poll")) }
  end
  th5.join
  srv5.close

  seen_states = []
  exhausted = nil
  reel.use_cassette("jobs/poll", record: :none) do
    3.times { seen_states << Net::HTTP.get(URI("http://127.0.0.1:#{port5}/poll")) }
    begin
      Net::HTTP.get(URI("http://127.0.0.1:#{port5}/poll"))
    rescue SpinReel::UnhandledRequestError
      exhausted = "unhandled"
    end
  end
  puts "ordered_replay=#{seen_states.join(",")} fourth=#{exhausted}"
  port5
end

# 6. :new_episodes replays existing and appends new, while :all overwrites
def check_record_modes(dir, port5)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  raw_extra = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nextra"
  srv6, port6, th6 = serve_once([raw_extra])
  reel.use_cassette("jobs/poll", record: :new_episodes) do
    first_again = Net::HTTP.get(URI("http://127.0.0.1:#{port5}/poll"))
    new_call = Net::HTTP.get(URI("http://127.0.0.1:#{port6}/extra"))
    puts "new_episodes=#{first_again},#{new_call}"
  end
  th6.join
  srv6.close
  puts "new_episodes_count=#{JSON.parse(File.read(reel.cassette_path("jobs/poll")))["interactions"].length}"

  raw_fresh = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nfresh"
  srv7, port7, th7 = serve_once([raw_fresh])
  reel.use_cassette("jobs/poll", record: :all) do
    puts "all_record=#{Net::HTTP.get(URI("http://127.0.0.1:#{port7}/fresh"))}"
  end
  th7.join
  srv7.close
  puts "all_count=#{JSON.parse(File.read(reel.cassette_path("jobs/poll")))["interactions"].length}"
end

# 7. Matchers: :host, :path, :query (order-insensitive), :body mismatch, :headers mismatch
def check_matchers(dir, port1, port3)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  secret = SECRET
  encoded_secret = ENCODED_SECRET
  scrubbed_reel = scrubbing_reel(dir)
  raw_q = "HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\nmatched"
  srv8, port8, th8 = serve_once([raw_q])
  reel.use_cassette("search/query", record: :once) do
    Net::HTTP.get(URI("http://127.0.0.1:#{port8}/search?b=2&a=1"))
  end
  th8.join
  srv8.close

  reel.use_cassette("search/query", record: :none, match_requests_on: %i[method host path query]) do
    puts "query_reordered=#{Net::HTTP.get(URI("http://127.0.0.1:9999/search?a=1&b=2"))}"
  end

  body_miss = refusal do
    reel.use_cassette("stripe/charges", record: :none, match_requests_on: %i[method uri body]) do
      Net::HTTP.post(URI("http://127.0.0.1:#{port1}/v1/charges"), '{"amount":999}')
    end
  end
  puts "body_mismatch=#{body_miss.start_with?("SpinReel::UnhandledRequestError:")}"

  header_miss = refusal do
    scrubbed_reel.use_cassette("stripe/secret_call", record: :none, match_requests_on: %i[method uri headers]) do
      Net::HTTP.post(
        URI("http://127.0.0.1:#{port3}/v1/secret?key=#{encoded_secret}&mode=live"),
        "{\"key\":\"#{secret}\"}",
        { "Content-Type" => "text/plain" }
      )
    end
  end
  puts "header_mismatch=#{header_miss.start_with?("SpinReel::UnhandledRequestError:")}"
end

# 8. Nested cassettes, SpinTrap restoration, SpinTrap::Transport, and validation errors
def check_nesting_and_errors(dir, port1, port2)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  SpinTrap.reset!
  SpinTrap.stub_request(:get, "https://preexisting.test/ping").to_return(body: "from-trap")
  reel.use_cassette("stripe/charges", record: :none) do
    reel.use_cassette("assets/logo", record: :none) do
      inner = Net::HTTP.get_response(URI("http://127.0.0.1:#{port2}/logo.png"))
      puts "nested_inner=#{inner.code}"
    end
    outer = Net::HTTP.get_response(URI("http://127.0.0.1:#{port1}/v1/profile"))
    puts "nested_outer=#{outer.code}"
  end
  puts "trap_preserved=#{Net::HTTP.get(URI("https://preexisting.test/ping"))}"

  SpinTrap.disable!
  reel.use_cassette("assets/logo", record: :none) do
    puts "enabled_inside=#{SpinTrap.enabled?}"
  end
  puts "restored_disabled=#{SpinTrap.enabled?}"
  SpinTrap.enable!

  reel.use_cassette("stripe/charges", record: :none) do
    t_res = SpinTrap::Transport.new.call(method: :get, uri: "http://127.0.0.1:#{port1}/v1/profile")
    puts "transport_replay=#{t_res.code}"
  end

  # Failed block must not save a partial cassette
  raw_abort = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
  srv9, port9, th9 = serve_once([raw_abort])
  begin
    reel.use_cassette("aborted/call", record: :once) do
      Net::HTTP.get(URI("http://127.0.0.1:#{port9}/abort"))
      raise "boom"
    end
  rescue RuntimeError
    nil
  end
  th9.join
  srv9.close
  puts "aborted_not_saved=#{!File.exist?(reel.cassette_path("aborted/call"))}"

  # Path traversal & argument guards
  puts "guard_traversal=#{refusal { reel.cassette_path("../escape") }}"
  puts "guard_abs=#{refusal { reel.cassette_path("/etc/passwd") }}"
  puts "guard_mode=#{refusal { SpinReel.new(cassette_dir: dir, record: :bogus) }}"
  puts "guard_matcher=#{refusal { SpinReel.new(cassette_dir: dir, match_requests_on: [:unknown]) }}"
  puts "guard_no_block=#{refusal { reel.use_cassette("jobs/poll") }}"

  # Malformed cassette files
  bad_json = File.join(dir, "bad_json.json")
  File.write(bad_json, "{not json")
  puts "bad_json=#{refusal { reel.use_cassette("bad_json") { nil } }.start_with?("SpinReel::CassetteFormatError:")}"

  bad_ver = File.join(dir, "bad_ver.json")
  File.write(bad_ver, '{"format":"spin-reel/99","interactions":[]}')
  puts "bad_ver=#{refusal { reel.use_cassette("bad_ver") { nil } }.start_with?("SpinReel::CassetteFormatError:")}"

  bad_b64 = File.join(dir, "bad_b64.json")
  File.write(bad_b64, JSON.generate({
    "format" => "spin-reel/1",
    "interactions" => [{
      "request" => { "method" => "get", "uri" => "http://a.test/", "headers" => {}, "body" => "", "body_encoding" => "utf-8" },
      "response" => { "status" => 200, "reason" => "OK", "headers" => {}, "body" => "%%%not-b64%%%", "body_encoding" => "base64" }
    }]
  }))
  puts "bad_b64=#{refusal { reel.use_cassette("bad_b64") { nil } }.start_with?("SpinReel::CassetteFormatError:")}"
end

# 9. Nearest-mismatch diagnostic diff in UnhandledRequestError
def check_nearest_mismatch(dir, port1)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  reel.use_cassette("stripe/charges", record: :none, match_requests_on: %i[method uri body]) do
    Net::HTTP.post(URI("http://127.0.0.1:#{port1}/v1/charges"), '{"amount":999}')
  end
  puts "diag_diff=missed"
rescue SpinReel::UnhandledRequestError => e
  has_nearest = e.message.include?("Nearest unused interaction: POST http://127.0.0.1:#{port1}/v1/charges")
  has_body_diff = e.message.include?("body: expected") && e.message.include?("999")
  puts "diag_diff=nearest:#{has_nearest} body:#{has_body_diff}"
end

# 10. Atomic write leaves no temp files behind
def check_temporary_files(dir)
  leftover_tmps = Dir.glob(File.join(dir, "**", "*.tmp.*"))
  puts "atomic_no_tmps=#{leftover_tmps.empty?}"
end

# 11. PUT, PATCH, DELETE, HEAD recording and replay
def check_verbs(dir)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  verb_resps = [
    "HTTP/1.1 200 OK\r\nContent-Length: 3\r\nConnection: close\r\n\r\nput",
    "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\npatch",
    "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n",
    "HTTP/1.1 200 OK\r\nX-Head: yes\r\nContent-Length: 99\r\nConnection: close\r\n\r\n"
  ]
  srv10, port10, th10 = serve_once(verb_resps)
  reel.use_cassette("verbs/all", record: :once) do
    Net::HTTP.start("127.0.0.1", port10) do |http|
      http.put("/item/1", "a")
      http.patch("/item/1", "b")
      http.delete("/item/1")
      http.head("/item/1")
    end
  end
  th10.join
  srv10.close

  reel.use_cassette("verbs/all", record: :none) do
    Net::HTTP.start("127.0.0.1", port10) do |http|
      r_put = http.put("/item/1", "a")
      r_patch = http.patch("/item/1", "b")
      r_del = http.delete("/item/1")
      r_head = http.head("/item/1")
      puts "verbs=#{r_put.body},#{r_patch.body},#{r_del.code},#{r_head.code}:#{r_head["x-head"]}"
    end
  end
end

# 12. ParsedUri edge cases (IPv6, userinfo, fragment, empty path, placeholder)
def check_parsed_uris
  u_ipv6 = SpinReel::ParsedUri.parse("http://user:pass@[::1]:8080/api/<TOKEN>?x=1#frag")
  u_bare = SpinReel::ParsedUri.parse("https://Example.COM")
  puts "parsed_ipv6=#{u_ipv6.host}|#{u_ipv6.path}|#{u_ipv6.query}"
  puts "parsed_bare=#{u_bare.host}|#{u_bare.path}|#{u_bare.query}"
end

# 13. Reusable dispatcher across 20 sequential cassettes and 2-thread isolated replay
def check_threads(dir, port1, port2)
  reel = SpinReel.new(cassette_dir: dir, record: :none)
  20.times do
    reel.use_cassette("assets/logo", record: :none) do
      res = Net::HTTP.get_response(URI("http://127.0.0.1:#{port2}/logo.png"))
      raise "unexpected #{res.code}" unless res.code == "200"
    end
  end
  puts "reusable_20=ok"

  t_a = Thread.new do
    reel.use_cassette("stripe/charges", record: :none) do
      Net::HTTP.get_response(URI("http://127.0.0.1:#{port1}/v1/profile")).code
    end
  end
  t_b = Thread.new do
    reel.use_cassette("assets/logo", record: :none) do
      Net::HTTP.get_response(URI("http://127.0.0.1:#{port2}/logo.png")).code
    end
  end
  puts "concurrent_threads=#{t_a.value},#{t_b.value}"
end

# 14. Compressed replies are unpacked, so the app can read them and secrets in them are found
def check_compressed(dir)
  packed = ["1f8b08009987366b0003ab562ac9cf4ecd53b202d205c5a9c945a925864ab500bd3088b116000000"].pack("H*")
  reel = SpinReel.new(cassette_dir: dir, filter_sensitive: { "<TOKEN>" => "topsecret1" })
  server, port, thread = serve_once(["HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: #{packed.bytesize}\r\nConnection: close\r\n\r\n#{packed}".b])
  reel.use_cassette("zip/live", record: :once) { puts "gzip_live=#{Net::HTTP.get(URI("http://127.0.0.1:#{port}/"))}" }
  thread.join
  server.close
  reel.use_cassette("zip/live") { puts "gzip_replay=#{Net::HTTP.get(URI("http://127.0.0.1:#{port}/"))}" }
  leak = refusal { reel.use_cassette("zip/live") { Net::HTTP.get(URI("http://127.0.0.1:#{port}/x?key=topsecret1")) } }
  puts "error_leaks=#{leak.include?("topsecret1")} placeholder=#{leak.include?("key=<TOKEN>")}"
end

# 15. A secret is found however it is escaped
def check_escapes
  scrubber = SpinReel::Scrubber.new(filter_sensitive: { "<ODD>" => "a b/c\"d" })
  ["a b/c\"d", "a+b%2Fc%22d", "a%20b%2Fc%22d", "a%20b%2fc%22d", "a b/c\\\"d", "a b\\/c\\\"d"].each { |text| puts "escaped=#{scrubber.scrub_string(text)}" }
end

# 16. A cassette that ends first leaves the others on
def check_cassettes_overlap(dir)
  reel = SpinReel.new(cassette_dir: dir)
  server, port, thread = serve_once(["HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nreal"])
  SpinTrap.disable!
  first_open = Queue.new
  second_open = Queue.new
  first_done = Queue.new
  first = Thread.new do
    reel.use_cassette("blank") do
      first_open << true
      second_open.pop
    end
    first_done << true
  end
  second = Thread.new do
    first_open.pop
    reel.use_cassette("blank") do
      second_open << true
      first_done.pop
      refusal { Net::HTTP.get(URI("http://127.0.0.1:#{port}/forbidden")) }.start_with?("SpinReel::UnhandledRequestError")
    end
  end
  puts "still_replaying=#{second.value}"
  first.join
  puts "trap_restored=#{SpinTrap.enabled?}"
  SpinTrap.enable!
  thread.kill
  server.close
end

# 17. Recording in one thread lets nothing out of another
def check_recording_beside_others(dir)
  reel = SpinReel.new(cassette_dir: dir)
  server, port, thread = serve_once(["HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nreal"])
  slow = TCPServer.new("127.0.0.1", 0)
  asked = Queue.new
  answer = Queue.new
  slow_thread = Thread.new do
    sock = slow.accept
    while (line = sock.gets)
      break if line.strip.empty?
    end
    asked << true
    answer.pop
    sock.write("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nslow")
    sock.close
  end
  recording = Thread.new { reel.use_cassette("slow", record: :once) { Net::HTTP.get(URI("http://127.0.0.1:#{slow.addr[1]}/")) } }
  asked.pop
  refused = refusal { reel.use_cassette("blank") { Net::HTTP.get(URI("http://127.0.0.1:#{port}/forbidden")) } }
  puts "blocked_while_recording=#{refused.start_with?("SpinReel::UnhandledRequestError")}"
  answer << true
  puts "recorded=#{recording.value}"
  slow_thread.join
  slow.close
  thread.kill
  server.close
end

Dir.mktmpdir("spin-reel-test-") do |dir|
  port1 = check_record_and_replay(dir)
  port2 = check_binary_bodies(dir)
  port3 = check_scrubbing(dir)
  check_unhandled_requests(dir)
  port5 = check_order(dir)
  check_record_modes(dir, port5)
  check_matchers(dir, port1, port3)
  check_nesting_and_errors(dir, port1, port2)
  check_nearest_mismatch(dir, port1)
  check_temporary_files(dir)
  check_verbs(dir)
  check_parsed_uris
  check_threads(dir, port1, port2)
  check_compressed(dir)
  check_escapes
  File.write(File.join(dir, "blank.json"), '{"format":"spin-reel/1","interactions":[]}')
  check_cassettes_overlap(dir)
  check_recording_beside_others(dir)
end
