require "test_helper"

class RackAttackThrottledResponderTest < ActiveSupport::TestCase
  def build_request(turbo_frame: nil, uri: nil, period:, epoch_time:)
    query = uri ? "?uri=#{CGI.escape(uri)}" : ""
    env = Rack::MockRequest.env_for("/dereference/card#{query}")
    env["HTTP_TURBO_FRAME"] = turbo_frame if turbo_frame
    env["rack.attack.match_data"] = {
      period: period, epoch_time: epoch_time, limit: 300, count: 301, discriminator: "1.2.3.4"
    }
    Rack::Attack::Request.new(env)
  end

  test "Retry-After is the seconds remaining in the current fixed window, not the full period" do
    request = build_request(period: 300, epoch_time: 250)
    status, headers, _body = Rack::Attack.throttled_responder.call(request)

    assert_equal 429, status
    assert_equal "50", headers["Retry-After"]
  end

  test "plain-text response for a non-turbo-frame request states the wait time" do
    request = build_request(period: 60, epoch_time: 45)
    status, headers, body = Rack::Attack.throttled_responder.call(request)

    assert_equal 429, status
    assert_equal "text/plain", headers["Content-Type"]
    assert_equal "15", headers["Retry-After"]
    assert_match "15s", body.first
  end

  test "turbo-frame response includes a matching frame, the URI, and the wait time" do
    request = build_request(turbo_frame: "card-1", uri: "http://example.org/x", period: 300, epoch_time: 100)
    status, headers, body = Rack::Attack.throttled_responder.call(request)

    assert_equal 429, status
    assert_equal "text/html", headers["Content-Type"]
    assert_equal "200", headers["Retry-After"]
    assert_match '<turbo-frame id="card-1">', body.first
    assert_match "example.org", body.first
    assert_match "200s", body.first
  end
end

class RackAttackThrottleLoggingTest < ActiveSupport::TestCase
  test "a throttle notification logs the rule, IP, counts, path and user agent" do
    env = Rack::MockRequest.env_for("/dereference/card", "REMOTE_ADDR" => "1.2.3.4", "HTTP_USER_AGENT" => "TestBot/1.0")
    env["rack.attack.matched"] = "dereference_card/ip"
    env["rack.attack.match_data"] = { count: 61, limit: 60, period: 60, epoch_time: 30 }
    request = Rack::Attack::Request.new(env)

    io = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    begin
      ActiveSupport::Notifications.instrument("throttle.rack_attack", request: request)
    ensure
      Rails.logger = original_logger
    end

    line = io.string
    assert_match "rack_attack throttle rule=dereference_card/ip", line
    assert_match "ip=1.2.3.4", line
    assert_match "count=61 limit=60 period=60", line
    assert_match "path=/dereference/card", line
    assert_match 'ua="TestBot/1.0"', line
  end
end

class RackAttackEntitySerialisationsThrottleTest < ActiveSupport::TestCase
  setup do
    @original_store = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    @app = Rack::Attack.new(->(_env) { [200, {}, ["ok"]] })
  end

  teardown do
    Rack::Attack.cache.store = @original_store
  end

  # Each request comes from a different IP, as in a distributed crawl.
  def statuses(path, count, method: "GET", cookie: nil, turbo_frame: nil)
    (1..count).map do |i|
      env = Rack::MockRequest.env_for(path, method: method, "REMOTE_ADDR" => "10.0.#{i / 250}.#{i % 250 + 1}")
      env["HTTP_COOKIE"] = cookie if cookie
      env["HTTP_TURBO_FRAME"] = turbo_frame if turbo_frame
      @app.call(env).first
    end
  end

  test "entity.jsonld is throttled globally once the limit is passed, whatever the IP" do
    result = statuses("/en/entity.jsonld?uri=http://example.org/x", 121)

    assert_equal [200], result.first(120).uniq
    assert_equal 429, result.last
  end

  test "entity.ttl and locale-less paths share the same global counter" do
    statuses("/entity.ttl?uri=http://example.org/x", 60)
    statuses("/fr/entity.jsonld?uri=http://example.org/x", 60)

    assert_equal [429], statuses("/entity.ttl?uri=http://example.org/x", 1)
  end

  test "the HTML entity page and its fragments are never throttled by this rule" do
    %w[/entity /en/entity /entity/property_claims].each do |path|
      assert_equal [200], statuses("#{path}?uri=http://example.org/x", 130).uniq, path
    end
  end

  test "non-GET requests are not counted" do
    assert_equal [200], statuses("/entity.jsonld", 130, method: "POST").uniq
  end

  test "dereference/external is throttled globally once the limit is passed, whatever the IP" do
    result = statuses("/en/dereference/external?uri=http://example.org/x", 61, cookie: "_nebula_session=abc")

    assert_equal [200], result.first(60).uniq
    assert_equal 429, result.last
  end

  test "anonymous dereference/external requests (no session cookie) do not use up the global cap" do
    assert_equal [200], statuses("/dereference/external?uri=http://example.org/x", 130).uniq
    assert_equal [200], statuses("/dereference/external?uri=http://example.org/x", 1, cookie: "_nebula_session=abc")
  end

  test "dereference/card has no global cap" do
    assert_equal [200], statuses("/dereference/card?uri=http://example.org/x", 130, turbo_frame: "card-1").uniq
  end
end

class RackAttackQueryShowBlocklistTest < ActiveSupport::TestCase
  setup do
    @app = Rack::Attack.new(->(_env) { [200, {}, ["ok"]] })
  end

  def call(path, method: "GET")
    @app.call(Rack::MockRequest.env_for(path, method: method, "REMOTE_ADDR" => "10.0.0.1"))
  end

  test "query/show without sparql is rejected with a plain 400 before reaching the app" do
    %w[/en/query/show?title=Event /fr/query/show?title=Types /query/show /query/show.csv?title=Place /en/query/show?sparql=].each do |path|
      status, headers, body = call(path)
      assert_equal 400, status, path
      assert_equal "text/plain", headers["Content-Type"]
      assert_match "sparql", body.first
    end
  end

  test "query/show with sparql reaches the app" do
    %w[/en/query/show?title=Event&sparql=list_events /query/show.csv?sparql=feeds_all].each do |path|
      assert_equal 200, call(path).first, path
    end
  end

  test "other paths without sparql are unaffected" do
    assert_equal 200, call("/en/query").first
    assert_equal 200, call("/en/entity?title=Event").first
  end
end

class RackAttackDereferenceCardBlocklistTest < ActiveSupport::TestCase
  setup do
    @app = Rack::Attack.new(->(_env) { [200, {}, ["ok"]] })
    RackAttackBlocklistLog.reset!
  end

  def call(path, turbo_frame: nil, method: "GET")
    env = Rack::MockRequest.env_for(path, method: method, "REMOTE_ADDR" => "10.0.0.1")
    env["HTTP_TURBO_FRAME"] = turbo_frame if turbo_frame
    @app.call(env)
  end

  test "a card request without a turbo frame is rejected with a plain 403 before reaching the app" do
    %w[/dereference/card?uri=http://schema.org/Event /en/dereference/card?frame_id=1&uri=x /fr/dereference/card].each do |path|
      status, headers, body = call(path)
      assert_equal 403, status, path
      assert_equal "text/plain", headers["Content-Type"]
      assert_equal "Forbidden\n", body.first
    end
  end

  test "a card request from a turbo frame reaches the app" do
    assert_equal 200, call("/en/dereference/card?frame_id=1&uri=x", turbo_frame: "card-1").first
  end

  test "other dereference paths are unaffected" do
    assert_equal 200, call("/dereference/external?uri=x").first
    assert_equal 200, call("/en/dereference/card/extra").first
  end

  test "query/show without sparql still gets its 400" do
    assert_equal 400, call("/en/query/show?title=Event").first
  end
end

class RackAttackBlocklistLogTest < ActiveSupport::TestCase
  setup { RackAttackBlocklistLog.reset! }
  teardown { RackAttackBlocklistLog.reset! }

  def blocked(user_agent, rule: "dereference_card/not_turbo_frame", ip: "1.2.3.4")
    env = Rack::MockRequest.env_for("/fr/dereference/card", "REMOTE_ADDR" => ip, "HTTP_USER_AGENT" => user_agent)
    env["rack.attack.matched"] = rule
    Rack::Attack::Request.new(env)
  end

  test "logs the first blocked request, then at most one line per rule per minute with the previous window's tally" do
    first = RackAttackBlocklistLog.record(blocked("BotA/1"), now: 0)
    assert_equal 'rack_attack blocklist rule=dereference_card/not_turbo_frame ip=1.2.3.4 path=/fr/dereference/card ua="BotA/1"', first

    assert_nil RackAttackBlocklistLog.record(blocked("BotA/1"), now: 10)
    assert_nil RackAttackBlocklistLog.record(blocked("BotB/2"), now: 59)

    line = RackAttackBlocklistLog.record(blocked("BotC/3", ip: "5.6.7.8"), now: 60)
    assert_match 'ip=5.6.7.8', line
    assert_match 'ua="BotC/3"', line
    assert_match 'previous_window_blocked=3 previous_top_uas=[2x "BotA/1", 1x "BotB/2"]', line
  end

  test "each rule has its own window" do
    assert RackAttackBlocklistLog.record(blocked("BotA/1"), now: 0)
    assert RackAttackBlocklistLog.record(blocked("BotA/1", rule: "query_show/missing_sparql"), now: 1)
  end

  test "a blocklisted request is logged through the Rack::Attack notification" do
    io = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    begin
      app = Rack::Attack.new(->(_env) { [200, {}, ["ok"]] })
      app.call(Rack::MockRequest.env_for("/dereference/card", "REMOTE_ADDR" => "10.0.0.2", "HTTP_USER_AGENT" => "TestBot/1.0"))
    ensure
      Rails.logger = original_logger
    end

    assert_match 'rack_attack blocklist rule=dereference_card/not_turbo_frame ip=10.0.0.2', io.string
    assert_match 'ua="TestBot/1.0"', io.string
  end
end

class LogUserAgentTest < ActiveSupport::TestCase
  test "logs the request's user agent when a controller starts processing" do
    headers = ActionDispatch::Http::Headers.from_hash("HTTP_USER_AGENT" => "Mozilla/5.0 (compatible; TestBot/1.0)")
    io = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    begin
      ActiveSupport::Notifications.instrument("start_processing.action_controller", headers: headers)
    ensure
      Rails.logger = original_logger
    end

    assert_match 'User-Agent: "Mozilla/5.0 (compatible; TestBot/1.0)"', io.string
  end
end

class RackAttackMetaExternalagentBlocklistTest < ActiveSupport::TestCase
  setup do
    @app = Rack::Attack.new(->(_env) { [200, {}, ["ok"]] })
    RackAttackBlocklistLog.reset!
  end

  def call(path, user_agent)
    @app.call(Rack::MockRequest.env_for(path, "REMOTE_ADDR" => "57.141.0.1", "HTTP_USER_AGENT" => user_agent))
  end

  META_EXTERNALAGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 " \
                       "(compatible; meta-externalagent/1.1 (+https://developers.facebook.com/docs/sharing/webmasters/crawler))"

  test "meta-externalagent gets a plain 403 on every path" do
    %w[/ /en/entity?uri=http://kg.artsdata.ca/resource/K1-1 /fr/query/show?sparql=list_events /robots.txt].each do |path|
      status, headers, body = call(path, META_EXTERNALAGENT)
      assert_equal 403, status, path
      assert_equal "text/plain", headers["Content-Type"]
      assert_equal "Forbidden\n", body.first
    end
  end

  test "the match ignores case" do
    assert_equal 403, call("/", "Meta-ExternalAgent/1.1").first
  end

  test "meta-webindexer gets a plain 403 on every path, even on turbo-frame card requests" do
    webindexer = META_EXTERNALAGENT.sub("meta-externalagent", "meta-webindexer")
    %w[/ /fr/entity?uri=http://kg.artsdata.ca/resource/K5-456 /fr/entity/unsupported_claims?uri=http://kg.artsdata.ca/resource/K5-456 /robots.txt].each do |path|
      status, headers, body = call(path, webindexer)
      assert_equal 403, status, path
      assert_equal "text/plain", headers["Content-Type"]
      assert_equal "Forbidden\n", body.first
    end

    env = Rack::MockRequest.env_for("/fr/dereference/card?uri=http://kg.artsdata.ca/resource/K23-1546",
                                    "REMOTE_ADDR" => "57.141.0.1", "HTTP_USER_AGENT" => webindexer,
                                    "HTTP_TURBO_FRAME" => "261607490")
    assert_equal 403, @app.call(env).first
    assert_equal "meta_webindexer", env["rack.attack.matched"]
  end

  test "Meta's link-preview fetchers and browsers are not blocked" do
    assert_equal 200, call("/", "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)").first
    assert_equal 200, call("/", META_EXTERNALAGENT.sub("meta-externalagent", "meta-externalfetcher")).first
    assert_equal 200, call("/", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/145.0.0.0 Safari/537.36").first
    assert_equal 200, call("/", nil).first
  end
end

class RackAttackLightpandaBlocklistTest < ActiveSupport::TestCase
  setup do
    @app = Rack::Attack.new(->(_env) { [200, {}, ["ok"]] })
    RackAttackBlocklistLog.reset!
  end

  def call(path, user_agent, headers = {})
    @app.call(Rack::MockRequest.env_for(path, { "REMOTE_ADDR" => "213.172.70.3", "HTTP_USER_AGENT" => user_agent }.merge(headers)))
  end

  test "Lightpanda gets a plain 403 on every path" do
    %w[/ /en/entity?uri=http://kg.artsdata.ca/resource/K1-1 /entity/property_claims?uri=http://kg.artsdata.ca/resource/K1-1 /job_status /robots.txt].each do |path|
      status, headers, body = call(path, "Lightpanda/1.0")
      assert_equal 403, status, path
      assert_equal "text/plain", headers["Content-Type"]
      assert_equal "Forbidden\n", body.first
    end
  end

  test "Lightpanda is blocked even on turbo-frame card requests" do
    env = Rack::MockRequest.env_for("/en/dereference/card?uri=http://kg.artsdata.ca/resource/K1-20",
                                    "REMOTE_ADDR" => "213.172.70.3", "HTTP_USER_AGENT" => "Lightpanda/1.0",
                                    "HTTP_TURBO_FRAME" => "317200292")
    assert_equal 403, @app.call(env).first
    assert_equal "lightpanda", env["rack.attack.matched"]
  end

  test "the match ignores case" do
    assert_equal 403, call("/", "lightpanda/2.0").first
  end

  test "browsers are not blocked" do
    assert_equal 200, call("/", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/145.0.0.0 Safari/537.36").first
    assert_equal 200, call("/", nil).first
  end
end
