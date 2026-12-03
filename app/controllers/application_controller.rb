class ApplicationController < ActionController::Base
  helper_method :ensure_access, :user_has_access?, :level_2_access?, :user_signed_in?
  before_action :set_locale, :check_session_expiry, :maintenance_mode?, :announcement_flash
  append_view_path "doc"

  # A failed turbo-frame request (an exception raised while handling it)
  # has no matching <turbo-frame id="..."> in Rails' default error
  # response, so Turbo has nothing to swap in and the frame is silently
  # left blank. Applies app-wide; a controller that wants its own
  # handling (e.g. DereferenceController#failed_dereference, which also
  # covers a non-turbo-frame jsonld format) can still define its own
  # `rescue_from StandardError`, which takes precedence over this one.
  rescue_from StandardError, with: :render_turbo_frame_error

  def announcement_flash
    if Rails.application.config.announcement_enabled &&
       Rails.application.config.announcement_message.present?
      announcement_start = (Rails.application.config.respond_to?(:announcement_start_time) && Rails.application.config.announcement_start_time) || nil
      now = Time.now.to_i
      one_week = 7 * 24 * 60 * 60
      on_home = (request.path == root_path || request.path == "/")
      if on_home
        if announcement_start.nil? || now - announcement_start < one_week
          flash.now[:notice] = Rails.application.config.announcement_message
        end
      elsif session[:announcement_shown].nil?
        if announcement_start.nil? || now - announcement_start < one_week
          flash.now[:notice] = Rails.application.config.announcement_message
        end
        session[:announcement_shown] = true
      end
    end
  end
  



  def maintenance_mode?
    if Rails.application.config.feature_maintenance_mode_enabled
      flash.notice = "Artsdata is currently undergoing maintenance. Some features may be unavailable."
    end
  end
  
  # The session cookie keeps the handle after the GitHub token expires, which
  # makes the user look signed in. Clear it and tell the user.
  def check_session_expiry
    return if controller_name == "github" && action_name == "callback"
    return unless session[:handle].present? && !user_signed_in?

    logout
    flash.now[:alert] = t("nav.session_expired")
  end

  # Check if user is signed in and has a valid session
  def user_signed_in?
    return false unless session[:handle].present?
      
    return false unless session[:github_authenticated_time].present? && session[:github_expires_in].present?

    return false if Time.now.utc - Time.parse(session[:github_authenticated_time]) > session[:github_expires_in]

    true
  end

  def user_uri
    if session[:handle].present?
      "https://github.com/#{session[:handle]}#this"
    end
  end

  # Ensure user is signed in, otherwise notify and redirect
  def user_signed_in!
    unless user_signed_in?
      logout
      flash[:alert] = "You must be logged in to access this section. Artsdata uses GitHub.com accounts which can be created for free."
      halt_and_redirect
      return
    end
  end

  # Log out user by clearing session data
  def logout
    session[:github_authenticated] = false
    session[:github_expires_in] = nil
    session[:github_authenticated_time] = nil
    session[:handle] = nil
    session[:name] = nil
    session[:token] = nil
    session[:teams] = nil
    session[:accounts] = nil
  end

  def authenticate_databus_user!
    return true if  Rails.env.test?

    user_signed_in!
    return unless user_signed_in?

    if session[:accounts].present?
      return true
    else
      flash[:alert] = "Please request that #{session[:handle]} be added to an Artsdata Databus team."
      halt_and_redirect
      return
    end
  end

  # Check if user is signed in and has permission to use the feature
  def ensure_access(feature)
    return if Rails.env.test?

    user_signed_in!
    return unless user_signed_in?

    unless user_has_access?(feature)
      flash[:alert] = "You do not have access to this feature. Please request access to the '#{feature}' feature from an Artsdata admin at artsdata-support@capacoa.ca."
      halt_and_redirect
      return
    end

    # Dynamically check feature flag (e.g., feature_minting_enabled, feature_refresh_entity_enabled)
    flag_name = "feature_#{feature}_enabled"
    if Rails.application.config.respond_to?(flag_name) && Rails.application.config.public_send(flag_name) == false
      flash[:alert] = "The '#{feature}' feature is temporarily disabled for maintenance. Try again later."
      halt_and_redirect
      return
    end
  end

  # Level 2 access check (Artsdata Admins), independent of any specific feature flag
  def level_2_access?
    session[:teams].present? && session[:teams].any? { |team| team.key?("10808270") }
  end

  # Role-Based Access Control (RBAC) pattern
  # Github Team IDs:
  #     Level 2: 10808270 (Artsdata Admins)
  #     Level 1: 10808293 (Artsdata Editors)
  def user_has_access?(feature)
    return false unless session[:teams].present?

    case feature
    when "cms_links" # Level 2
      return session[:teams].any? { |team| team.key?("10808270") }
    when "minting" 
      return session[:teams].any? { |team| team.key?("10808270") || team.key?("10808293") } 
    when "sparql_manager" # Level 2
      return session[:teams].any? { |team| team.key?("10808270") }
    when "ical"
      return session[:teams].any? { |team| team.key?("10808270") || team.key?("10808293") }
    when "delete_entity"
      return session[:teams].any? { |team| team.key?("10808270") }
    when "delete_statement"
      return session[:teams].any? { |team| team.key?("10808270") || team.key?("10808293") }
    when "update_statement_rank"
      return session[:teams].any? { |team| team.key?("10808270") || team.key?("10808293") }
    when "deprecate_statement" # deprecating a claim is a rank change: same teams as update_statement_rank
      return user_has_access?("update_statement_rank")
    when "refresh_entity"
      return session[:teams].any? { |team| team.key?("10808270") || team.key?("10808293")  }
    when "merge_entity" # Level 1 and 2
      return session[:teams].any? { |team| team.key?("10808270") || team.key?("10808293") }
    when "batch_operations"
      return session[:teams].any? { |team| team.key?("10808270") }
    else
      false
    end
  end

  def halt_and_redirect
    if request.content_type == "application/json"
      # For JSON requests (AJAX), responds with JSON redirect URL and flash instead of HTTP redirect.
      render json: { redirect_url: request.referer || root_path, }, status: :unauthorized
    else 
      # fallback to normal redirect for non-JSON requests
      redirect_back(fallback_location: root_path)
    end
  end

  def set_locale
    I18n.locale = params[:locale] || I18n.default_locale
  end

  # Any action that mutates an entity's data (deleting/reranking a
  # statement, deleting the entity, refreshing it from source) needs to
  # clear that URI's cached views, or the page's turbo-frames - and any
  # other page dereferencing the same URI as a card - would keep serving
  # the pre-edit data for up to their cache's TTL. Keyed the same way as
  # `dereference_controller#card`, `entity_controller`'s
  # unsupported_claims/derived_statements,
  # and `source_graph_controller#show`.
  def expire_entity_view_caches(uri)
    Rails.cache.delete(["dereference_card", uri])
    I18n.available_locales.each do |locale|
      Rails.cache.delete(["entity_unsupported_claims", uri, locale])
      Rails.cache.delete(["entity_derived_statements", uri, locale])
      Rails.cache.delete(["source_graph_show", uri, locale])
    end
  end

  # Non-frame requests are unaffected: the exception is re-raised, so
  # Rails' normal error handling runs exactly as it did before this
  # rescue_from existed.
  def render_turbo_frame_error(exception)
    raise exception unless turbo_frame_request?

    Rails.logger.error("#{exception.class}: #{exception.message}\n#{exception.backtrace&.first(10)&.join("\n")}")

    render html: TurboFrameError.html(
      frame_id: turbo_frame_request_id,
      message: "Could not load: #{exception.message}",
      detail: params[:uri]
    ).html_safe, status: :ok
  end

  # TODO: Figure out if this is needed
  # def default_url_options
  #   { locale: I18n.locale }
  # end
end
