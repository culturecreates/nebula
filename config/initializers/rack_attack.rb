class Rack::Attack
  # Rack::Attack defaults to Rails.cache, but this app's cache_store is
  # :null_store in development unless `rails dev:cache` is toggled on, and
  # isn't explicitly set in production either - give Rack::Attack its own
  # dedicated in-memory store so throttling always works regardless of the
  # app's cache configuration.
  self.cache.store = ActiveSupport::Cache::MemoryStore.new

  # Don't throttle requests from the local machine (dev/test).
  safelist("allow-localhost") do |req|
    ["127.0.0.1", "::1"].include?(req.ip)
  end

  # Reject /query/show without a sparql= param before it reaches Rails. A
  # crawler on rotating IPs requests ~2,500 truncated Data Feeds links
  # (e.g. /query/show?title=Event) in a single minute around 15:30 UTC most days; each one
  # only raised ParameterMissing (400), but the burst filled Puma's threads
  # and queued every other request behind it (30s H12 timeouts on
  # 2026-11-11). No real request omits sparql=, so this is safe and costs
  # almost nothing. Per-IP throttles can't catch it: every request has a
  # different IP.
  blocklist("query_show/missing_sparql") do |req|
    req.get? && req.path =~ %r{\A/(en|fr)?/?query/show(\.\w+)?\z} && req.params["sparql"].blank?
  end

  # Reject /dereference/card requests that aren't turbo-frame requests. The
  # card URLs only appear as <turbo-frame src> on entity pages, and
  # DereferenceController#require_turbo_frame already answers 403 without the
  # Turbo-Frame header, but only after the whole Rails stack has run. A crawler
  # on rotating IPs follows those src links (~100 a second on 2026-11-28, one
  # request per IP), and even its cheap 403s queued real requests into 30s H12
  # timeouts. Browsers always send the header, so answering here changes
  # nothing for them.
  blocklist("dereference_card/not_turbo_frame") do |req|
    req.get? && req.path =~ %r{\A/(en|fr)?/?dereference/card\z} && req.get_header("HTTP_TURBO_FRAME").blank?
  end

  # Reject Meta's AI-training crawler on every path. It ignores robots.txt
  # (it requested the disallowed /dereference/card URLs on 2026-11-28).
  blocklist("meta_externalagent") do |req|
    req.user_agent.to_s.downcase.include?("meta-externalagent")
  end

  # Reject Meta's search crawler (meta-webindexer) on every path too. On
  # 2026-12-05 it was ~40% of production traffic (84 of 205 requests in a
  # 90-second log sample) from Meta's 57.141.0.x range, mostly the uncached
  # Turbo-frame endpoints under entity pages, each one a SPARQL round trip.
  # Link previews when someone shares a URL (facebookexternalhit,
  # meta-externalfetcher) are still allowed.
  blocklist("meta_webindexer") do |req|
    req.user_agent.to_s.downcase.include?("meta-webindexer")
  end

  # Reject the Lightpanda headless browser on every path. On 2026-11-30 it was
  # ~80% of production traffic (163 of ~200 requests in a 31-second log
  # sample) from 21 IPs. It runs JavaScript, so it sends the Turbo-Frame header
  # and passes dereference_card/not_turbo_frame, and it loads every lazy frame
  # on each entity page. Its default user agent is "Lightpanda/1.0".
  blocklist("lightpanda") do |req|
    req.user_agent.to_s.downcase.include?("lightpanda")
  end

  # General ceiling on all requests.
  # (~1/sec sustained, generous enough for scripted/automated dereferencing
  # of entity URIs, but stops broad floods).
  throttle("req/ip", limit: 300, period: 5.minutes) do |req|
    req.ip
  end

  # Stricter ceiling on the homepage specifically, since that's the page
  # being repeatedly hit by bot traffic.
  # No normal visitor reloads the homepage that often.
  throttle("home/ip", limit: 20, period: 1.minute) do |req|
    req.ip if req.get? && req.path =~ %r{\A/(en|fr)?/?\z}
  end

  # /dereference/card fans out once per URI triple on an entity page, so allow
  # a busy page's burst but stop crawlers; /dereference/external fetches a
  # third-party site per request.
  throttle("dereference_card/ip", limit: 60, period: 1.minute) do |req|
    req.ip if req.get? && req.path =~ %r{\A/(en|fr)?/?dereference/card\z}
  end

  throttle("dereference_external/ip", limit: 10, period: 1.minute) do |req|
    req.ip if req.get? && req.path =~ %r{\A/(en|fr)?/?dereference/external}
  end

  # /dereference/external fetches a third-party site per request and each fetch
  # holds a Puma thread, so a distributed crawl (many IPs, each under the per-IP
  # limit above) can still exhaust them. Cap it globally too. /dereference/card
  # is deliberately not capped globally.
  # Only requests carrying a session cookie count: the action requires a login, so
  # anonymous crawler hits are just redirected to the homepage (cheap) and must not
  # use up the cap that signed-in users share. (Rack::Attack runs before the
  # session is decoded, so the cookie's presence is the best signal available.)
  throttle("dereference_external/global", limit: 60, period: 1.minute) do |req|
    if req.get? && req.path =~ %r{\A/(en|fr)?/?dereference/external} && req.cookies["_nebula_session"].present?
      "all"
    end
  end

  # Distributed crawlers stay under every per-IP limit, so cap the machine-readable
  # entity serialisations globally (keyed on a constant, not the IP). These are the
  # expensive requests (graph load + framing; .jsonld also self-fetches /context.jsonld).
  # The HTML /entity page and its fragments are deliberately not included.
  throttle("entity_serialisations/global", limit: 120, period: 1.minute) do |req|
    "all" if req.get? && req.path =~ %r{\A/(en|fr)?/?entity\.(jsonld|jsonlds|ttl|ttls|rdf)\z}
  end
end

# Keep the throttled response itself cheap - plain text, no view rendering.
# Exception: a throttled turbo-frame request (e.g. one of the many
# /dereference/card fan-out requests on a busy entity page) expects a
# response containing a matching <turbo-frame id="..."> to swap in: a
# plain-text body has no such element, so Turbo can't find anything to
# swap and the frame is silently left blank. Echo back a minimal frame
# with the URI and a short error instead, so the throttling is visible
# rather than looking like the card failed to load for no reason.
Rack::Attack.throttled_responder = lambda do |request|
  # Throttle windows are fixed, epoch-aligned periods (see
  # Rack::Attack::Cache#key_and_expiry), not rolling from the client's
  # first request - so the wait until the count resets is whatever's
  # left of the *current* period, not the full period every time.
  match_data = request.env["rack.attack.match_data"]
  retry_after = match_data[:period] - (match_data[:epoch_time] % match_data[:period])
  headers = { "Retry-After" => retry_after.to_s }

  frame_id = request.get_header("HTTP_TURBO_FRAME")
  if frame_id.present?
    body = TurboFrameError.html(
      frame_id: frame_id,
      message: "Too many requests - please try again in #{retry_after}s.",
      detail: request.params["uri"]
    )
    [429, headers.merge("Content-Type" => "text/html"), [body]]
  else
    [429, headers.merge("Content-Type" => "text/plain"), ["Too many requests. Please try again in #{retry_after}s.\n"]]
  end
end

# Same cheap plain-text style for blocklisted requests. A blocked crawler, or a
# card request without a turbo frame (the same 403 the controller would send),
# gets a 403. A query/show
# request without sparql= gets a 400 rather than Rack::Attack's default 403:
# the request is malformed, not forbidden.
Rack::Attack.blocklisted_responder = lambda do |request|
  if request.env["rack.attack.matched"] == "query_show/missing_sparql"
    [400, { "Content-Type" => "text/plain" }, ["Missing required parameter: sparql\n"]]
  else
    [403, { "Content-Type" => "text/plain" }, ["Forbidden\n"]]
  end
end

# Blocklisted requests never reach Rails, so they're logged here, but at most
# one line per rule per minute per process so a burst doesn't flood the log.
# The line names the request that opened the window and summarises the window
# before it: how many requests were blocked and their most common user agents.
#   heroku logs | grep "rack_attack blocklist"
module RackAttackBlocklistLog
  WINDOW = 60 # seconds
  MAX_USER_AGENTS = 20 # distinct user agents counted per window

  @mutex = Mutex.new
  @windows = {}

  # Returns the line it logged, or nil when the current window already has one.
  def self.record(request, now: Process.clock_gettime(Process::CLOCK_MONOTONIC))
    rule = request.env["rack.attack.matched"]
    user_agent = request.user_agent.to_s[0, 200]
    previous = nil
    @mutex.synchronize do
      window = @windows[rule]
      if window.nil? || now - window[:started] >= WINDOW
        previous = window
        @windows[rule] = { started: now, count: 1, user_agents: Hash.new(0).merge(user_agent => 1) }
      else
        window[:count] += 1
        user_agents = window[:user_agents]
        user_agents[user_agent] += 1 if user_agents.key?(user_agent) || user_agents.size < MAX_USER_AGENTS
        return nil
      end
    end

    line = "rack_attack blocklist rule=#{rule} ip=#{request.ip} path=#{request.path} ua=#{user_agent.inspect}"
    if previous
      top = previous[:user_agents].sort_by { |_ua, count| -count }.first(3).map { |ua, count| "#{count}x #{ua.inspect}" }
      line += " previous_window_blocked=#{previous[:count]} previous_top_uas=[#{top.join(', ')}]"
    end
    Rails.logger.warn(line)
    line
  end

  def self.reset!
    @mutex.synchronize { @windows.clear }
  end
end

ActiveSupport::Notifications.subscribe("blocklist.rack_attack") do |_name, _start, _finish, _id, payload|
  RackAttackBlocklistLog.record(payload[:request])
end

# Log each throttled request so the throttles' impact shows up in the app log
# (Heroku's router only records a bare status=429). One line per request,
# tagged with the rule name so it's easy to grep/count, e.g.
#   heroku logs | grep "rack_attack throttle" | grep dereference_card
ActiveSupport::Notifications.subscribe("throttle.rack_attack") do |_name, _start, _finish, _id, payload|
  req = payload[:request]
  match_data = req.env["rack.attack.match_data"] || {}
  Rails.logger.warn(
    "rack_attack throttle rule=#{req.env['rack.attack.matched']} ip=#{req.ip} " \
    "count=#{match_data[:count]} limit=#{match_data[:limit]} period=#{match_data[:period]} " \
    "path=#{req.path} ua=#{req.user_agent.inspect}"
  )
end
