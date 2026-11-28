# Log each request's user agent once, right after Rails' "Processing by ..."
# line, so a crawler can be identified from the app log (Heroku's router log
# has the client IP but no user agent). It runs inside the request, so the line
# carries the same [request_id] tag as the request's other lines.
ActiveSupport::Notifications.subscribe("start_processing.action_controller") do |_name, _start, _finish, _id, payload|
  user_agent = payload[:headers]&.[]("User-Agent")
  Rails.logger.info("  User-Agent: #{user_agent.to_s[0, 300].inspect}")
end
