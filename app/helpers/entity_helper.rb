module EntityHelper

  # Try to find a label or name for the URI
  # Otherwise display the URI
  # focus_node is the subject whose property is being labelled; SHACL results
  # are only shown when they were reported on that node (defaults to the page entity).
  def display_label(uri, check_shacl: true, focus_node: nil)
    return nil unless uri

    if check_shacl
      focus_node ||= RDF::URI(@entity.entity_uri)
      # Check for SHACL errors 
      query = RDF::Query.new
      query.patterns << RDF::Query::Pattern.new(:shacl, RDF::URI("http://www.w3.org/ns/shacl#focusNode"), focus_node )
      query.patterns << RDF::Query::Pattern.new(:shacl, RDF::URI("http://www.w3.org/ns/shacl#resultPath"), RDF::URI(uri) )
      query.patterns << RDF::Query::Pattern.new(:shacl, RDF::URI("http://www.w3.org/ns/shacl#resultMessage"), :message )
      solution = @entity.graph.query(query)
      if solution.first
        message = "<p style='color:red;'>#{solution.first[:message]}".html_safe
      else
        message = nil
      end
    end


    # Get labels 
    link = entity_path(uri: uri)
    query = RDF::Query.new
    query.patterns <<  RDF::Query::Pattern.new(RDF::URI(uri), RDF::URI("http://www.w3.org/2000/01/rdf-schema#label"), :label, {optional: true} )
    query.patterns << RDF::Query::Pattern.new(RDF::URI(uri), RDF::URI("http://schema.org/name"), :name, {optional: true} )
    solution = @entity.graph.query(query)
    if solution.first.count > 0
      label =  solution.first[:name]  ||  solution.first[:label] || "missing"
      "<a href='#{link}' rel='nofollow' target='_top'>#{label}</a>#{message}".html_safe
    else
      display_object(RDF::URI(uri))
    end
  end

  # Display RDF objects which may be URIs, blank nodes, literals or RDF statements.
  def display_object(obj)
    return if obj.nil?
    if obj.statement? 
      display_statement(obj)
    elsif obj.uri?
      display_uri(obj)
    elsif obj.literal?
      display_literal(obj)
    elsif obj.node? # blank node
      "Node (#{obj.to_s.truncate(20)})"
    else
      raise StandardError.new "Unexpected RDF class: #{obj.class.to_s}"
    end
  end

  # Display RDF object literal
  def display_literal(obj)
    if obj.value.starts_with?("http")
      "<span>#{obj.value} <a href='#{obj.value}' title='Open external webpage' target='_blank'>&nbsp;#{ render partial: 'shared/icon_link'}</a></span>".html_safe
    elsif obj.datatype?
      "<span>#{obj.value}<span style='color:gray;font-size: small'>&nbsp;#{use_prefix(obj.datatype)}</span></span>".html_safe 
    elsif obj.value.starts_with?("<a href='/")
      "<span><a href='/#{ I18n.locale }/#{obj.value.split("<a href='/").last}<span>".html_safe
    else
      html = html_markup?(obj.value)
      word_max = 30
      long = obj.value.split.length > word_max
      return "<span>#{literal_with_lang(obj)}</span>".html_safe unless html || long

      controllers = [("read-more" if long), ("html-toggle" if html)].compact.join(" ")
      read_more_values = long ? " data-read-more-more-text-value='Read more ↓' data-read-more-less-text-value='Read less ↑'" : ""
      content = long ? "<span class='nebula-field' data-read-more-target='content'>" : "<span>"
      "<div class='nebula-literal' data-controller='#{controllers}'#{read_more_values}>" \
        "#{literal_controls_panel(html: html, long: long)}#{content}#{literal_with_lang(obj)}</span>" \
        "</div>".html_safe
    end
  end

  # Bordered panel floated at the top right of a literal, holding the HTML source
  # switch (values with HTML) and the "Read more" button (long values).
  def literal_controls_panel(html:, long:)
    controls = []
    controls << html_source_toggle if html
    controls << "<button type='button' class='btn btn-link nebula-read-more' data-action='read-more#toggle'>Read more ↓</button>" if long
    "<div class='nebula-literal-controls'>#{controls.join}</div>"
  end

  def literal_with_lang(obj)
    value = literal_value(obj)
    value = "#{value}<span style='color:gray;font-size: small'>&nbsp;#{obj.language}</span>" if obj.language
    value.html_safe
  end

  # A value with HTML markup is shown rendered, with its escaped source alongside
  # (hidden) for the html-toggle Stimulus controller to switch to.
  def literal_value(obj)
    return with_visible_line_breaks(obj.value) unless html_markup?(obj.value)

    "<span data-html-toggle-target='rendered'>#{obj.value}</span>" \
      "<span class='nebula-html-source' data-html-toggle-target='source' hidden>#{ERB::Util.html_escape(obj.value)}</span>"
  end

  def html_source_toggle
    "<label class='form-check form-switch nebula-html-toggle' title='Show HTML source'>" \
      "<input class='form-check-input' type='checkbox' role='switch' aria-label='Show HTML source' data-action='change->html-toggle#toggle'>" \
      "<i class='fa-brands fa-html5'></i>" \
      "</label>"
  end

  # Literals are rendered as HTML, so line feeds in plain text would collapse into spaces.
  # Turn them into <br> tags, unless the value already contains HTML markup (whose own
  # tags control the layout).
  def with_visible_line_breaks(value)
    return value unless value.include?("\n")
    return value if html_markup?(value)

    value.strip.gsub(/\r?\n/, "<br>")
  end

  def html_markup?(value)
    value.match?(%r{</?[a-z][^>]*>}i)
  end

 # Display RDF::URI as a link
  def display_uri(uri)
    #uri = CGI.unescape(uri) # to correctly display cases with '#this' like http://localhost:3000/entity?uri=https%3A%2F%2Fsaumier.github.io%2Fgregory-saumier-finch.ttl%23this
    link = entity_path(uri: uri)
    char_max = 60
    display_uri = use_prefix(uri)
    display_uri = remove_protocol(display_uri)
    if display_uri.length > char_max
      display_uri = display_uri[0..char_max/2] + "..." + display_uri[-(char_max/2)..-1] 
    end
    
    # Properly escape values for security
    escaped_link = ERB::Util.html_escape(link)
    escaped_display_uri = ERB::Util.html_escape(display_uri)
    escaped_uri = ERB::Util.html_escape(uri)
    
    # Wrap in a container with clipboard functionality
    <<-HTML.html_safe
      <span class="uri-link-container--floating" data-controller="clipboard" data-clipboard-success-content-value="URI copied">
        <a href='#{escaped_link}' rel='nofollow' target='_top'>#{escaped_display_uri}</a>
        <span data-clipboard-target="source" style="display:none;">#{escaped_uri}</span>
        <a class="copy-uri-icon--floating copy-uri-icon" data-action="clipboard#copy" data-clipboard-target="button" title="Copy URI" style="margin-right: -0.5em;">
          <i class="fa-regular fa-copy"></i>
        </a>
      </span>
    HTML
  end

  def remove_protocol(uri)
    uri.to_s.gsub(%r{^https?://}, '')
  end

  def display_reference(uri)
    query = RDF::Query.new do
      pattern [RDF::URI(uri), :p, :o]
    end
    @entity.graph.query(query)
  end

  def display_statement(statement)
    "<< #{display_object(statement.subject)} #{display_object(statement.predicate)} #{display_object(statement.object)} >>".html_safe
  end

  # N-Triples-star representation of a statement used as the subject of an annotation, e.g. "<<<s> <p> <o>>>"
  def reified_subject_ntriples(statement)
    "<<#{statement.subject.to_ntriples} #{statement.predicate.to_ntriples} #{statement.object.to_ntriples}>>"
  end


  def date_display(date_time)
    begin
      I18n.l(Date.parse(date_time), format: :long)
    rescue
      ""
    end
   
  end

  def date_time_display(date_time)
    Time.zone = 'Eastern Time (US & Canada)'
    I18n.l(date_time.in_time_zone, format: :long)
  end

  def graphdb_link(uri)
    return "#{Rails.application.config.graph_api_endpoint}/resource?uri=#{CGI.escape(uri)}"
  end

  def cms_link(entity) # for non-artsdata URIs
    return "#{Rails.application.config.artsdata_api_endpoint}/resource?uri=#{CGI.escape(entity.entity_uri)}"
  end

  # External URIs that assert schema:sameAs this entity (Wikidata, VIAF, etc.) - i.e. the
  # entity's validated/authorized external identifiers, used to build the refresh dropdown so
  # a refresh can be scoped to a single source (see EntityController#refresh_sources).
  # Deliberately not cached: links are created by the external link API, which can't expire
  # Nebula's cache, and a newly linked source must show up right away.
  def authorized_external_identifier_sources(entity)
    e = Entity.new(entity_uri: entity.entity_uri)
    e.load_authorized_external_identifiers
    e.graph.query([RDF::URI(entity.entity_uri), RDF::URI("http://schema.org/sameAs"), nil]).map(&:object).uniq
  end

  def is_authoritative(uri)
    if uri.starts_with?("http://kg.artsdata.ca")
      true
    else
      false
    end
  end
end
