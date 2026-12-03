class EntityController < ApplicationController
  LOCAL_CONTEXT_DOCUMENT = JSON.parse(File.read(Rails.root.join("public", "context.jsonld"))).freeze

  before_action :check_delete_entity_access, only: [:destroy] # ensure user has permissions to delete entity
  before_action :check_delete_statement_access, only: [:delete_statement] # ensure user has permissions to delete statement like sameAs
  before_action :check_update_statement_rank_access, only: [:update_statement_rank] # ensure user has permissions to change an annotation's rank
  before_action :check_refresh_entity_access, only: [:refresh_sources] # ensure user has permissions to refresh an entity
  before_action :check_deprecate_statement_access, only: [:deprecate_statement, :undeprecate_statement] # same teams as changing a rank

  # Show an entity's asserted statements
  # /entity?uri=  --> HTML
  # /entity.ttl?uri=  --> Turtle
  # /entity.ttls?uri=  --> Turtle Star
  # /entity.jsonld?uri=&frameTemplate= --> JSON-LD (special template for schema_org)
  # /entity.jsonld?uri=  --> JSON-LD (default frame)
  # /entity.rdf?uri=  --> RDF/XML
  # /entity.jsonlds?uri=  --> JSON-LD Star
  # /entity.ttl?uri=  --> Turtle
  # /entity.ttls?uri=  --> Turtle Star
  # /entity.jsonlds?uri=  --> JSON-LD Star
  # /entity.rdf?uri=  --> RDF/XML
  def show
    uri = params.required(:uri)
    uri = "http://kg.artsdata.ca/resource/#{uri}" if !uri.starts_with?(/http:|https:|urn:/)
    uri.gsub!(' ', '+')
    @entity = Entity.new(entity_uri: uri)
    
    respond_to do |format|
      format.jsonld {
        # see https://json-ld.github.io/json-ld.org/spec/latest/json-ld-api-best-practices/
        @entity.load_graph_without_triple_terms
        frame_template = params[:frameTemplate]
        frame, context, jsonld = shape(@entity, frame_template)
        if frame.present?
          framed_jsonld = JSON::LD::API.frame(jsonld, frame)
          @compacted_jsonld = JSON::LD::API.compact(framed_jsonld, context, expanded: false) # Or expand: JSON::LD::Context.new().parse(nebula_context_url)
       
          if frame_template == "schema_org" 
            render template: "entity/show_schema", formats: [:html], content_type: 'text/html'
          else
            render json: @compacted_jsonld, content_type: 'application/ld+json'
          end
        else
          flash.alert = "This JSON-LD could not be generated. [template #{frame_template}]."
          redirect_back(fallback_location: root_path) 
        end
      }
      format.jsonlds {
        Rails.logger.debug "rendering expanded jsonld-star..."
        @entity.load_graph
        render json: JSON::LD::API::fromRdf(@entity.graph), content_type: 'application/ld+json'
      }
      format.ttl { 
        Rails.logger.debug "rendering turtle..."
        @entity.load_graph_without_triple_terms
        render plain: @entity.graph.dump(:turtle, standard_prefixes: true), content_type: 'text/turtle'
      }
      format.ttls { 
        Rails.logger.debug "rendering turtle-star..."
        @entity.load_graph
        render plain: @entity.graph.dump(:turtle, standard_prefixes: true), content_type: 'text/turtle'
      }
      format.rdf { 
        Rails.logger.debug "rendering rdf..."
        @entity.load_graph_without_triple_terms
        render xml: @entity.graph.dump(:rdfxml, validate: false, standard_prefixes: true), content_type: 'application/rdf+xml'
      }
      # render in entity view
      format.all { 
        @entity.load_graph

        # Crawlers request /entity?uri= for spam URLs (shorteners, redirect
        # chains, SEO pages) that Artsdata has never seen. Answer those with
        # a small 404 instead of the full page, whose lazy frames would each
        # run another SPARQL query.
        if unknown_external_uri?(@entity)
          response.headers["X-Robots-Tag"] = "noindex"
          render "unknown_external", formats: [:html], status: :not_found
          next
        end

        if @entity.errors.any?
          flash.alert = @entity.errors.join(", ")
        end
        @show_all_claims_button = true if user_signed_in?
        @show_add_sameas_button = true if user_signed_in?
        @target_types = [
     #     RDF::Vocab::SCHEMA.Event,
     #     RDF::Vocab::SCHEMA.Person,
         RDF::Vocab::SCHEMA.Organization,
     #     RDF::Vocab::SCHEMA.PerformingGroup,
          RDF::Vocab::SCHEMA.Place
      ]

        # TODO: add SHACL validation if artsdata entity

        # Force HTML rendering even if the request negotiates turbo_stream
        # (e.g. Turbo following a redirect_back after an unauthorized delete_statement),
        # since no turbo_stream template exists for this action.
        render "show", formats: [:html]
       }
    end
  end

  def property_claims
    uri = params[:subject]
    @predicate = RDF::URI(params[:predicate])
    @graph_name_uri = params[:graph_name_uri]
    @triple_inverted = params[:triple_inverted]
    @entity = Entity.new(entity_uri: uri)
    @entity.property_claims(predicate: @predicate)
  end

  # claims (quoted triples) for properties that have no assertions (triples)
  # /entity/unsupported_claims?uri=[canonical URI]
  def unsupported_claims
    uri = params[:uri]
    @entity = Rails.cache.fetch(["entity_unsupported_claims", uri, I18n.locale], expires_in: 10.minutes) do
      entity = Entity.new(entity_uri: uri)
      entity.load_claims
      entity
    end
  end

  # modified date of an Artsdata entity, linked to <uri>_dataset
  # /entity/date_modified?uri=[canonical URI]
  def date_modified
    @entity = Entity.new(entity_uri: params[:uri])
    return unless @entity.entity_uri.starts_with?("http://kg.artsdata.ca")

    @date_modified = @entity.date_modified
    # fall back to the minting date; it has no revisions to show
    @date_generated = @entity.date_generated if @date_modified.blank?
  end

  # authorized_external_identifiers
  # /entity/authorized_external_identifiers?uri=[canonical URI]
  # Deliberately not cached: links are created by the external link API,
  # which can't expire Nebula's cache, and a newly linked entity must show
  # up right away.
  def authorized_external_identifiers
    @entity = Entity.new(entity_uri: params[:uri])
    @entity.load_authorized_external_identifiers
  end

  # per-source items of the refresh dropdown, loaded in a lazy turbo-frame
  # when the dropdown is first opened so the SPARQL query stays off the
  # entity page load (see entity/_refresh_dropdown.html.erb)
  # /entity/refresh_sources?uri=[canonical URI]
  def refresh_sources
    @entity = Entity.new(entity_uri: params.required(:uri))
  end

  # derived statements (inverse path)
  # /entity/derived_statements?uri=[canonical URI]
  def derived_statements
    uri = params[:uri]
    @entity = Rails.cache.fetch(["entity_derived_statements", uri, I18n.locale], expires_in: 10.minutes) do
      entity = Entity.new(entity_uri: uri)
      entity.load_derived_statements
      entity
    end
  end

  # DELETE /entity
  # delete an entity by URI
  # this will delete all statements about the entity
  # and all statements that are derived from it
  # /entity?uri=[canonical URI]
  def destroy
    uri = params[:uri]
    @entity = Entity.new(entity_uri: uri)
    if @entity.delete
      expire_entity_view_caches(uri)
      flash.notice = "Deleted entity #{uri}."
    else
      flash.alert = "Could not delete entity #{uri}."
    end
    redirect_to entity_path(uri: uri)
  end

  # DELETE /entity/statement
  def delete_statement
    entity_uri = params[:entity_uri]
    @entity = Entity.new(entity_uri: entity_uri)
    if @entity.delete_statement(
      graph_name_uri: params[:graph_name_uri],
      subject: params[:subject_ntriples],
      predicate: params[:predicate_ntriples],
      object: params[:object_ntriples],
      triple_inverted: params[:triple_inverted],
      base_predicate: params[:base_predicate_ntriples],
      base_object: params[:base_object_ntriples],
      root_subject: params[:root_subject_ntriples],
      path_predicates: Array(params[:path_predicates])
    )
      expire_entity_view_caches(entity_uri)
      flash.notice = "Deleted statement in graph"
      flash[:notice_uri] = params[:graph_name_uri]
    else
      flash.alert = "Could not delete statement."
    end

    redirect_back(fallback_location: entity_path(uri: entity_uri))
  end

  def update_statement_rank
    entity_uri = params[:entity_uri]
    @entity = Entity.new(entity_uri: entity_uri)
    if @entity.update_statement_rank(
      graph_name_uri: params[:graph_name_uri],
      base_subject: params[:base_subject_ntriples],
      base_predicate: params[:base_predicate_ntriples],
      base_object: params[:base_object_ntriples],
      old_predicate: params[:old_predicate_ntriples],
      new_predicate: params[:new_predicate_ntriples],
      annotation_object: params[:annotation_object_ntriples],
      root_subject: params[:root_subject_ntriples],
      path_predicates: Array(params[:path_predicates])
    )
      expire_entity_view_caches(entity_uri)
      flash.notice = "Updated statement rank"
      flash[:notice_uri] = params[:graph_name_uri]
    else
      flash.alert = "Could not update statement rank."
    end

    redirect_back(fallback_location: entity_path(uri: entity_uri))
  end

  # Give a claim the deprecated rank (see Entity#deprecate_statement), then refresh the entity so
  # artsdata-api recalculates its asserted value. The ranking logic lives there, not here.
  def deprecate_statement
    entity_uri = params[:entity_uri]
    reason = params[:reason_uri]
    if !DeprecationReason.valid?(reason)
      flash.alert = t("entity.deprecate.flash.reason_required")
    elsif params[:graph_name_uri] != Entity::CORE_GRAPH_URI
      flash.alert = t("entity.deprecate.flash.failed")
    elsif Entity.new(entity_uri: entity_uri).deprecate_statement(
      **claim_params,
      source: params[:annotation_object_ntriples],
      reason: reason,
      note: params[:note],
      note_language: params[:note_language],
      agent: user_uri
    )
      flash.notice = t("entity.deprecate.flash.deprecated", reason: DeprecationReason.label(reason))
      refresh_after_rank_change(entity_uri)
    else
      flash.alert = t("entity.deprecate.flash.failed")
    end

    redirect_back(fallback_location: entity_path(uri: entity_uri))
  end

  def undeprecate_statement
    entity_uri = params[:entity_uri]
    if params[:graph_name_uri] == Entity::CORE_GRAPH_URI && Entity.new(entity_uri: entity_uri).undeprecate_statement(
      **claim_params,
      source: params[:annotation_object_ntriples].presence,
      agent: user_uri
    )
      flash.notice = t("entity.deprecate.flash.undone")
      refresh_after_rank_change(entity_uri)
    else
      flash.alert = t("entity.deprecate.flash.undo_failed")
    end

    redirect_back(fallback_location: entity_path(uri: entity_uri))
  end

  private

  # The fields that identify a claim, as the deprecate modal and the undo form send them.
  def claim_params
    {
      base_subject: params[:base_subject_ntriples],
      base_predicate: params[:base_predicate_ntriples],
      base_object: params[:base_object_ntriples],
      root_subject: params[:root_subject_ntriples],
      path_predicates: Array(params[:path_predicates]),
      base_object_content: Array(params[:base_object_content])
    }
  end

  # The rank is saved either way; if the refresh fails, the asserted value is recalculated at the
  # entity's next refresh instead.
  def refresh_after_rank_change(entity_uri)
    error = ArtsdataMaintenanceService.refresh_entity(entity_uri, publisher: user_uri)
    flash.alert = t("entity.deprecate.flash.refresh_failed", error: error) if error
    expire_entity_view_caches(entity_uri)
  end

  # An external URI Artsdata has no statements about or references, requested
  # by an anonymous visitor. Signed-in users still get the External Resource
  # page so they can dereference it. A failed graph load never counts, so a
  # GraphDB problem doesn't turn real pages into 404s.
  def unknown_external_uri?(entity)
    return false if user_signed_in?
    return false if entity.entity_uri.start_with?("http://kg.artsdata.ca/")
    return false if entity.errors.any? || entity.graph.count > 0

    !entity.referenced_as_object?
  end

  def check_delete_entity_access
    ensure_access("delete_entity")
  end

  def check_delete_statement_access
    ensure_access("delete_statement")
  end

  def check_update_statement_rank_access
    ensure_access("update_statement_rank")
  end

  def check_refresh_entity_access
    ensure_access("refresh_entity")
  end

  def check_deprecate_statement_access
    ensure_access("deprecate_statement")
  end

  # determine the shape for JSON-LD output
  # Frame_template can be "schema_org" or nil
  def shape(entity, frame_template)
    Rails.logger.debug "Determining shape for entity: #{entity.entity_uri} with frame template: #{frame_template}"
    if frame_template
      if frame_template == "schema_org"
        entity_class = entity.type.value.split('/').last.downcase
        entity_class = "event" if entity_class == "eventseries" # Use 'event' for schema.org EventSeries
        file_path = Rails.root.join("app","services", "frames", "schema_org", "#{entity_class}_frame.jsonld")
        begin
          raise StandardError, "no frame file for entity class #{entity_class}" unless ["event","person","place","organization"].include? entity_class 
          frame = JSON.parse(File.read(file_path)) 
        rescue StandardError => e
          Rails.logger.debug "Error parsing frame: #{e.message}"
          return
        end
        context = "http://schema.org"
        
        # Transform graph to work with schema.org @context
        # Add location, performers and organizers
        if entity_class == "event"
          entity.load_event_nested_entities
        end
        graph = entity.graph.dup
        graph = convert_dates(graph)
        graph = convert_eventStatus(graph)
        graph = convert_eventAttendanceMode(graph)
        graph = transform_image(graph)
        graph = pick_language(graph, I18n.locale)
        jsonld = JSON::LD::API::fromRdf(graph)
      else
        Rails.logger.debug "No matching frame template: #{e.message}"
        frame = nil
      end
    else
      frame = nil
    end
    if !frame || !frame.is_a?(Hash)
      # use default frame if no valid frame is provided
      frame = {
        '@type' => entity.type.value,
        '@id' => entity.entity_uri.to_s,
        '@embed'=> '@once' # Default is @once
      }
      # use artsdata @context if no valid frame is provided
      context = preload_local_context("#{request.scheme}://#{request.host_with_port}/context.jsonld")
      # use graph without any transforms if no valid frame is provided
      jsonld = JSON::LD::API::fromRdf(@entity.graph)
    end

    return [frame, context, jsonld]
  end

  # The JSON-LD gem would fetch our own /context.jsonld over HTTP from inside the
  # request, which needs a second free Puma thread and stalls the app (30s H12
  # timeouts) once every thread is busy. Register the file from public/ as a
  # preloaded context for that URL so it is read from disk; the URL is still what
  # appears in the output. Returns the URL.
  def preload_local_context(url)
    key = RDF::URI(url).canonicalize
    key.scheme = "http" if key.scheme == "https" # same key the gem looks up
    unless JSON::LD::Context::PRELOADED.key?(key.to_s)
      JSON::LD::Context.add_preloaded(key.to_s) do
        JSON::LD::Context.new(unfrozen: true).parse(LOCAL_CONTEXT_DOCUMENT["@context"])
      end
    end
    url
  end

  def transform_image(graph)
    update_string = <<-SPARQL
      PREFIX schema: <http://schema.org/>
      DELETE {
        ?s schema:image ?image .
      }
      INSERT {
        ?s schema:image [
          a schema:ImageObject ;
          schema:url ?image_uri ;
        ]  .
      }
      WHERE {
        ?s schema:image ?image .
        FILTER NOT EXISTS { ?image a schema:ImageObject }
        BIND(URI(str(?image)) AS ?image_uri)
      }
    SPARQL
    update = SPARQL.parse(update_string, update: true)
    graph.query(update)
    return graph
  end


  def convert_eventStatus(graph)
    update_string = <<-SPARQL
      PREFIX xsd: <http://www.w3.org/2001/XMLSchema#>
      PREFIX schema: <http://schema.org/>
      DELETE {
        ?s schema:eventStatus ?eventStatus .
      }
      INSERT {
        ?s schema:eventStatus ?eventStatus_str .
      }
      WHERE {
        ?s schema:eventStatus ?eventStatus .
        BIND(str(?eventStatus) AS ?eventStatus_str)
      }
    SPARQL
    update = SPARQL.parse(update_string, update: true)
    graph.query(update)
    return graph
  end

  def convert_eventAttendanceMode(graph)
    update_string = <<-SPARQL
      PREFIX xsd: <http://www.w3.org/2001/XMLSchema#>
      PREFIX schema: <http://schema.org/>
      DELETE {
        ?s schema:eventAttendanceMode ?attendanceMode .
      }
      INSERT {
        ?s schema:eventAttendanceMode ?attendanceMode_str .
      }
      WHERE {
        ?s schema:eventAttendanceMode ?attendanceMode .
        BIND(str(?attendanceMode) AS ?attendanceMode_str)
      }
    SPARQL
    update = SPARQL.parse(update_string, update: true)
    graph.query(update)
    return graph
  end

  # Convert xsd:dateTime and xsd:date to schema:Date
  def convert_dates(graph)
    update_string = <<-SPARQL
      PREFIX xsd: <http://www.w3.org/2001/XMLSchema#>
      PREFIX schema: <http://schema.org/>
      DELETE {
        ?s ?p ?o .
      }
      INSERT {
        ?s ?p ?o_new .
      }
      WHERE {
        ?s ?p ?o .
        FILTER(isLiteral(?o))
        FILTER (DATATYPE(?o) IN (xsd:dateTime, xsd:date))
        BIND(str(?o) AS ?o_str)
        BIND(STRDT(?o_str, schema:Date) AS ?o_new)
      }
    SPARQL
    update = SPARQL.parse(update_string, update: true)
    graph.query(update)
    return graph
  end


  # Add non-language tagged literal
  # TODO: use lang to set first choice language
  def pick_language(graph, lang)
    update_string = <<-SPARQL
      PREFIX rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#>

      # This SPARQL ensures that all language-tagged strings have a preferred non-language tagged literal 
      # using English and then French as a fallback
      # If a language-tagged string does not have an English fallback, it will be added

      INSERT {
      ?s ?p ?o_pref 
      }
      WHERE {
        ?s ?p ?o .
        # Find all language-tagged strings
        FILTER (DATATYPE(?o) = rdf:langString)

        # Check if there is already a preferred value without a language tag
        OPTIONAL {
          ?s ?p ?o_none .
          FILTER (LANG(?o_none) = "")
        }
        # If there is no preferred value, add one using english or french as fallback
        FILTER (!BOUND(?o_none))
        OPTIONAL {
          ?s ?p ?o_primary .
          FILTER (LANG(?o_primary) = "#{lang}")
        }
        OPTIONAL {
          ?s ?p ?o_secondary .
          FILTER (LANG(?o_secondary) != "#{lang}")
        }
        BIND(STR(COALESCE(?o_primary,?o_secondary)) AS ?o_pref)

      }
    SPARQL
    update = SPARQL.parse(update_string, update: true)
    graph.query(update)
    return graph
  end
 
end
