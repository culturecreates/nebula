require 'timeout'

class Entity
  attr_accessor :entity_uri, :graph, :start_date, :card, :graph_uri, :errors

  # Timeout to dereference Wikidata entities not in Artsdata, to prevent bottlenecks if Wikidata is slow.
  WIKIDATA_QUERY_TIMEOUT = 2 # seconds
  DEREFERENCE_TIMEOUT = 15 # seconds
  # Largest external page /dereference/external will read into memory.
  MAX_DEREFERENCE_BYTES = 5 * 1024 * 1024
  DEREFERENCE_ACCEPT = "application/ld+json, text/turtle, application/rdf+xml, application/n-triples, text/html;q=0.8".freeze

  def initialize(**h) 
    @entity_uri = h[:entity_uri]
    @graph = h[:graph]
    @card = {}
    @errors = []
  end

  # Try to get a label of name property
  # Return RDF::Literal that may contain language
  # TODO: return in I18n.locale set by user in UI
  def label
    solution = @graph.query([RDF::URI(@entity_uri), RDF::URI("http://www.w3.org/2000/01/rdf-schema#label"), nil])
    return  solution.first.object if solution.count > 0
  
    solution = @graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/name"), nil])
    return solution.first.object if solution.count > 0

    solution = @graph.query([RDF::URI(@entity_uri), RDF::URI("http://www.w3.org/2004/02/skos/core#prefLabel"), nil])
    return solution.first.object if solution.count > 0
    return nil
  end

  # schema:disambiguatingDescription as an RDF::Literal (may carry a language).
  # Prefers the UI locale, then English, then any value.
  def disambiguating_description
    return nil if @graph.nil?

    literals = @graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/disambiguatingDescription"), nil])
                     .objects.select { |o| o.literal? && o.value.present? }
    return nil if literals.empty?

    [I18n.locale.to_s, "en"].each do |lang|
      match = literals.find { |l| l.language.to_s == lang }
      return match if match
    end
    literals.first
  end

  def k_number
     return @entity_uri.split("http://kg.artsdata.ca/resource/").last
  end

  # Try to get image uri from schema.org/image property or schema.org/image/url property
  def image
    solution = @graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/image"), nil])
    if solution.count > 0
      s = solution.first.object
      if s.node? # if blank node
        image = @graph.query([s, RDF::URI("http://schema.org/url"), nil])
        image.first.object.value if image.count > 0
      else
        s.value if s.value.end_with?("jpg") || s.value.end_with?("png") || s.value.end_with?("jpeg")
      end
    end
  end
  

  # Try to get a top level type of the entity
  def top_level_type
    # The card sparql adds inferred types to additionalType
    solution =  @graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/additionalType"), :nil])
    # try to return top level type using inferred types
    top_type = nil
    solution.each do |s|
      if ["http://schema.org/Event",
          "http://schema.org/EventSeries",
          "http://schema.org/Place",
          "http://schema.org/Person",
          "http://schema.org/Organization",
          "http://schema.org/PerformanceWork"].include?(s.object.value)
          top_type = s.object
        break
      end
    end

    if top_type
      return top_type
    elsif solution.count > 0
      return solution.first.object
    else
      return RDF::URI("http://schema.org/Thing")
    end
  end

  def type
    solution =  @graph.query([RDF::URI(@entity_uri), RDF.type, :nil])
    type = solution&.first&.object
    solution.each do |s|
      if ["http://schema.org/Event",
          "http://schema.org/EventSeries",
          "http://schema.org/Place",
          "http://schema.org/Person",
          "http://schema.org/Organization"].include?(s.object.value)
        type = s.object
        break
      end
    end

    if type
      return type
    else
      return RDF::URI("http://schema.org/Thing")
    end
  end

  def method_missing(m,*args,&block)
    if m.to_s == 'main_image'
      ""
    else
      "missing"
    end 
  end

  def load_shacl_into_graph(shacl_name) 
    shacl = "app/services/shacls/#{shacl_name}"
    @graph << RDF::Graph.load(shacl)
  end

  def load_graph_into_graph(graph_part)
    @graph << graph_part
  end

  # Apply the contruct sparql (url) to the local graph inorder to add new triples
  def construct_sparql(sparql_url)
    sparql = SparqlLoader.load_url(sparql_url)
    puts "SPARQL contruct: #{sparql}"
    @graph = SPARQL.execute(sparql, @graph, update: true)
  end

  # Cards are short summaries of entities loaded from the triple store
  def load_card
    sparql =  SparqlLoader.load('load_card', [
      'URI_PLACEHOLDER', self.entity_uri
    ])
    @graph = construct_turtle(sparql)

    if @graph.count < 4 
      if self.entity_uri =~ /wikidata/ # then try Wikidata
        sparql =  SparqlLoader.load('load_card_wikidata', [
          'URI_PLACEHOLDER', self.entity_uri
        ])
        @graph = construct_turtle(sparql,"wikidata")
      end
    end

    @card[:start_date] = graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/startDate"), nil])&.first&.object&.value
    @card[:end_date] = graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/endDate"), nil])&.first&.object&.value
    @card[:location_name] = graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/location"), nil])&.first&.object&.value
    @card[:postal_code] = graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/postalCode"), nil])&.first&.object&.value
    @card[:locality] = graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/addressLocality"), nil])&.first&.object&.value
    @card[:street_address] = graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/streetAddress"), nil])&.first&.object&.value
    @card[:disambiguating_description] = graph.query([RDF::URI(@entity_uri), RDF::URI("http://schema.org/disambiguatingDescription"), nil])&.first&.object&.value
    @card[:name_language] = graph.query([RDF::URI(@entity_uri), RDF::URI("http://www.w3.org/2000/01/rdf-schema#label"), nil])&.first&.object&.language

    # calculate day span when startDate and endDate are present
    @card[:day_span] =  if  @card[:start_date] && @card[:end_date]
                          days = 1 + ( (Time.parse(@card[:end_date]) - Time.parse(@card[:start_date])) / (60 * 60 * 24)).to_i 
                          if days > 1
                            "spans #{days} days"
                          else
                            "single day"
                          end
                        end 
  end

  # load rdf from external URL
  # The page is fetched once, with a byte cap, and parsed from memory so a huge
  # or hostile response can't balloon the worker's heap.
  def dereference
    headers = { "User-Agent" => "artsdata-crawler" }
    begin
      body, content_type = fetch_limited(headers)
      @graph = parse_dereferenced(body, content_type)
      raise "No JSON-LD, RDFa or microdata found on this page" if @graph.empty?
    rescue ResponseTooLarge => e
      raise StandardError, e.message
    rescue RDF::FormatError
      raise StandardError, "Could not detect structured data (JSON-LD, RDFa or microdata) on this page."
    rescue StandardError => e
      msg = "Could not detect structured data. #{e}"
      if msg.end_with?("Connection reset by peer")
        msg += ". The destination may be blocking user-agent: 'artsdata-crawler'"
      end
      raise StandardError, msg
    end
  end

  class ResponseTooLarge < StandardError; end

  # Stream the response and abort as soon as it exceeds MAX_DEREFERENCE_BYTES.
  # Returns [body, content_type].
  def fetch_limited(headers)
    body = String.new
    headers = headers.merge("Accept" => DEREFERENCE_ACCEPT)
    response = Timeout.timeout(DEREFERENCE_TIMEOUT) do
      HTTParty.get(self.entity_uri, headers: headers, timeout: 15) do |fragment|
        body << fragment
        raise ResponseTooLarge, "The page is larger than #{MAX_DEREFERENCE_BYTES / 1.megabyte}MB and was not loaded." if body.bytesize > MAX_DEREFERENCE_BYTES
      end
    end
    [body.force_encoding(Encoding::UTF_8), response.headers["content-type"].to_s]
  end

  # Parse an RDF serialization by content type, otherwise (HTML, or a type with
  # no reader) look for embedded JSON-LD, RDFa and microdata.
  def parse_dereferenced(body, content_type)
    reader_class = RDF::Reader.for(content_type: content_type.split(";").first.to_s.strip) unless content_type.include?("html")
    return load_html_structured_data(body) unless reader_class

    graph = RDF::Graph.new
    begin
      reader_class.new(body, base_uri: self.entity_uri, rdfstar: true) { |reader| graph << reader }
    rescue RDF::FormatError
      return load_html_structured_data(body)
    end
    graph
  end

  # Extract JSON-LD, RDFa and microdata from an HTML web page.
  def load_html_structured_data(html)
    base = self.entity_uri
    graph = RDF::Graph.new

    doc = Nokogiri::HTML(html)
    scripts = doc.css('script[type="application/ld+json"]')
    scripts.each do |script|
      begin
        JSON::LD::Reader.new(script.text, base_uri: base, rdfstar: true) { |reader| graph << reader }
      rescue StandardError => e
        Rails.logger.warn("Skipping invalid JSON-LD block at #{base}: #{e.message}")
      end
    end

    # The RDFa reader also parses embedded JSON-LD, which would duplicate the
    # blank nodes read above, so hand the HTML readers a copy without scripts.
    scripts.each(&:remove)
    markup = doc.to_html

    [RDF::RDFa::Reader, RDF::Microdata::Reader].each do |reader_class|
      begin
        reader_class.new(markup, base_uri: base) { |reader| graph << reader }
      rescue StandardError => e
        Rails.logger.warn("#{reader_class} failed at #{base}: #{e.message}")
      end
    end
    graph
  end

  def property_claims(predicate:)
    sparql =  SparqlLoader.load('entity_model/property_claims', [
      'URI_PLACEHOLDER', self.entity_uri,
      'PROPERTY_PLACEHOLDER', predicate
    ])
    @graph = construct_turtle(sparql)
  end

  def load_claims
    sparql =  SparqlLoader.load('load_rdfstar_claims_graph', [
      'entity_uri_placeholder', self.entity_uri
    ])
    @graph = construct_turtle(sparql)
  end

  # Return: [{source_graph: graph_uri, graph_rank: rank, graph_name: name}]
  def load_source_graph_info
    sparql =  SparqlLoader.load('entity_model/load_source_graph_info', [
      'entity_uri_placeholder', self.entity_uri
    ])
    @graph = construct_turtle(sparql)
    source_graphs = @graph.query([RDF::URI(self.entity_uri), RDF::Vocab::VOID.inDataset, nil]).objects
    response = []
    source_graphs.each do |g| 
      graph = { source_graph: nil, graph_rank: nil, graph_name: nil }
      graph[:source_graph] = g&.value
      graph[:graph_rank] = @graph.query([g, RDF::Vocab::SCHEMA.ratingValue, nil]).objects.first&.value 
      graph[:graph_name] = @graph.query([g, RDF::Vocab::SCHEMA.name, nil]).objects.first&.value
      response << graph 
    end
    return response
  end

  # schema:dateModified and prov:generatedAtTime are stored on the <uri>_dataset
  # resource, not on the entity
  def date_modified
    dataset_dates[:modified]
  end

  def date_generated
    dataset_dates[:generated]
  end

  def dataset_dates
    return @dataset_dates if defined?(@dataset_dates)

    sparql = SparqlLoader.load('entity_model/load_date_modified', [
      'entity_uri_placeholder', self.entity_uri
    ])
    response = artsdata_client.execute_sparql(sparql)
    row = response[:code] == 200 ? response.dig(:message, 0) : nil
    @dataset_dates = {
      modified: parse_dataset_date(row&.dig("date_modified", "value")),
      generated: parse_dataset_date(row&.dig("date_generated", "value"))
    }
  rescue StandardError => e
    Rails.logger.error("Entity#dataset_dates failed for #{entity_uri}: #{e.message}")
    @dataset_dates = { modified: nil, generated: nil }
  end

  def parse_dataset_date(value)
    value.present? ? Time.zone.parse(value) : nil
  end

  def load_authorized_external_identifiers
    sparql =  SparqlLoader.load('entity_model/load_authorized_external_identifiers', [
      'entity_uri_placeholder', self.entity_uri
    ])
    @graph = construct_turtle(sparql)
  end

  def load_derived_statements
    sparql =  SparqlLoader.load('load_rdfstar_inverse_graph', [
      'entity_uri_placeholder', self.entity_uri
    ])
    @graph = construct_turtle(sparql)
  end

  def delete
    return false if @entity_uri.blank?
    sparql = SparqlLoader.load('delete_entity', [
      'entity_uri_placeholder', self.entity_uri
    ])
    response = artsdata_update_client.update(sparql)
    if response
      true
    else
      false
    end
  rescue => e
    puts "Error deleting entity: #{e.message}"
    false
  end

  # subject may be a blank node's N-Triples label (e.g. "_:b0"), which is only meaningful
  # within the SPARQL result that produced it and can't be matched in a fresh request. When
  # that's the case, root_subject/path_predicates must describe the join path that reaches it
  # from a real, addressable subject, so the query can re-bind it instead of naming it.
  # base_predicate/base_object, when given, mean "subject" is the base subject of an
  # annotation and the resolved term should be wrapped as a reified << subject predicate object >>.
  def delete_statement(graph_name_uri:, subject:, predicate:, object:, triple_inverted: false, base_predicate: nil, base_object: nil, root_subject: nil, path_predicates: [])
    return false if graph_name_uri.blank? || subject.blank? || predicate.blank? || object.blank?
    return false unless valid_graph_uri?(graph_name_uri)

    triple_inverted = ActiveModel::Type::Boolean.new.cast(triple_inverted)

    if triple_inverted
      subject, object = object, subject
    end

    resolved_subject, path_where = resolve_subject_path(subject, root_subject, path_predicates)
    return false if resolved_subject.nil?

    subject_term = if base_predicate.present? && base_object.present?
      "<<#{resolved_subject} #{base_predicate} #{base_object}>>"
    else
      resolved_subject
    end

    # A blank-node object has the same "can't be referenced by label across requests" problem
    # as a blank-node subject. There's no need for a join path to find it though, since it's
    # directly bound by (subject, predicate) in this same query — so leave ?OBJECT_PLACEHOLDER
    # as a real SPARQL variable (skip substituting it) and cascade-delete its own direct
    # properties, so the edit doesn't leave an orphaned, unreachable blank node behind.
    object_is_blank = object.starts_with?("_:")

    substitutions = [
      'GRAPH_NAME_URI_PLACEHOLDER', graph_name_uri,
      '# PATH_WHERE_PLACEHOLDER', path_where,
      '<SUBJECT_PLACEHOLDER>', subject_term,
      '<PREDICATE_PLACEHOLDER>', predicate,
      '# OBJECT_CASCADE_DELETE_PLACEHOLDER', object_is_blank ? '?OBJECT_PLACEHOLDER ?op ?oo .' : '',
      '# OBJECT_CASCADE_WHERE_PLACEHOLDER', object_is_blank ? 'OPTIONAL { ?OBJECT_PLACEHOLDER ?op ?oo . }' : ''
    ]
    substitutions += ['?OBJECT_PLACEHOLDER', object] unless object_is_blank

    sparql = SparqlLoader.load('entity_model/delete_statement', substitutions)

    response = artsdata_update_client.update(sparql)
    if response
      if triple_inverted && predicate == "<http://schema.org/sameAs>"
        # Also delete the inverse statement of the sameAs. Wikidata is usually linked as sameAs.
        if delete_statement(graph_name_uri: graph_name_uri, subject: object, predicate: predicate, object: subject)
          true
        else
          false
        end
      else
        true
      end
    else
      false
    end
  rescue => e
    puts "Error deleting statement: #{e.message}"
    false
  end

  # Swap the predicate of an annotation (RDF-star) triple, e.g. to change a source's
  # rank between prov:hadPrimarySource and prov:wasDerivedFrom, keeping the same
  # reified base statement and annotation object. See delete_statement's comment above
  # for root_subject/path_predicates (base_subject may be a blank node).
  def update_statement_rank(graph_name_uri:, base_subject:, base_predicate:, base_object:, old_predicate:, new_predicate:, annotation_object:, root_subject: nil, path_predicates: [])
    return false if graph_name_uri.blank? || base_subject.blank? || base_predicate.blank? || base_object.blank? || old_predicate.blank? || new_predicate.blank? || annotation_object.blank?
    return false unless valid_graph_uri?(graph_name_uri)

    resolved_base_subject, path_where = resolve_subject_path(base_subject, root_subject, path_predicates)
    return false if resolved_base_subject.nil?

    # A blank-node base_object has the same unreferenceable-label problem as a blank-node
    # base_subject (see delete_statement above). It's already directly bound by the required
    # WHERE pattern below (base_subject, base_predicate, old_predicate, annotation_object
    # together uniquely identify it), so just leave ?BASE_OBJECT_PLACEHOLDER as a real SPARQL
    # variable (skip substituting it) instead of naming the unreferenceable blank node.
    substitutions = [
      'GRAPH_NAME_URI_PLACEHOLDER', graph_name_uri,
      '# PATH_WHERE_PLACEHOLDER', path_where,
      '<BASE_SUBJECT_PLACEHOLDER>', resolved_base_subject,
      '<BASE_PREDICATE_PLACEHOLDER>', base_predicate,
      '<OLD_PREDICATE_PLACEHOLDER>', old_predicate,
      '<NEW_PREDICATE_PLACEHOLDER>', new_predicate,
      '?ANNOTATION_OBJECT_PLACEHOLDER', annotation_object
    ]
    substitutions += ['?BASE_OBJECT_PLACEHOLDER', base_object] unless base_object.starts_with?("_:")

    sparql = SparqlLoader.load('entity_model/update_statement_rank', substitutions)

    response = artsdata_update_client.update(sparql)
    response ? true : false
  rescue => e
    puts "Error updating statement rank: #{e.message}"
    false
  end

  CORE_GRAPH_URI = "http://kg.artsdata.ca/core".freeze
  NOTE_LANGUAGE_PATTERN = /\A[a-z]{2,3}(-[A-Za-z0-9]{2,8})*\z/

  # Give a claim (a quoted triple in the core graph) the deprecated rank, Wikidata-style, so
  # refresh never asserts it (culturecreates/artsdata-api#311):
  #   << s p o >> wikibase:rank wikibase:DeprecatedRank ; wdt:P2241 <reason> ; rdfs:comment "note"@lang .
  # +reason+ must be one of DeprecationReason.uris. The note is written only when it isn't blank.
  # +source+ is the claim's prov:wasDerivedFrom/hadPrimarySource object; the claim is found
  # through it. A blank-node +base_object+ (e.g. an address) is bound by the link, the source and
  # +base_object_content+: its direct properties as "<predicate> object" N-Triples pairs. A
  # blank-node +base_subject+ is reached through root_subject/path_predicates, as in
  # delete_statement. +agent+ is who is logged as having done it.
  def deprecate_statement(base_subject:, base_predicate:, base_object:, source:, reason:, note: nil, note_language: "en",
                          agent: nil, root_subject: nil, path_predicates: [], base_object_content: [])
    return false unless DeprecationReason.valid?(reason)
    source_term = parse_ntriples_term(source)
    return false unless source_term&.uri?
    claim = claim_pattern(base_subject, base_predicate, base_object, root_subject, path_predicates, base_object_content)
    return false if claim.nil?

    note = note.to_s.strip
    note_language = note_language.presence || "en"
    return false unless note_language.match?(NOTE_LANGUAGE_PATTERN)
    note_insert = if note.present?
                    "#{claim[:quoted]} rdfs:comment #{RDF::Literal.new(note, language: note_language).to_ntriples} ."
                  else
                    ""
                  end

    comment = ["Deprecated #{claim[:description]}", "Source: #{source_term}",
               "Reason: #{DeprecationReason.label(reason, locale: :en)} (#{reason})"] # logs are in English
    comment << "Note: #{note}" if note.present?

    activity, activity_subs = activity_substitutions("deprecate", agent)
    sparql = SparqlLoader.load_with('entity_model/deprecate_statement', activity_subs.merge(claim_substitutions(claim)).merge(
      '<SOURCE_PLACEHOLDER>' => source_term.to_ntriples,
      '<REASON_PLACEHOLDER>' => RDF::URI(reason).to_ntriples,
      '# NOTE_INSERT_PLACEHOLDER' => note_insert,
      '# ACTIVITY_COMMENT_INSERT_PLACEHOLDER' => activity_comment(activity, comment)
    ))

    artsdata_update_client.update(sparql) ? true : false
  rescue => e
    puts "Error deprecating statement: #{e.message}"
    false
  end

  # Undo deprecate_statement: remove the claim's rank, reason and note. +source+ is optional, so a
  # claim can still be undone after its source drops the value. Arguments as in deprecate_statement.
  def undeprecate_statement(base_subject:, base_predicate:, base_object:, source: nil, agent: nil,
                            root_subject: nil, path_predicates: [], base_object_content: [])
    claim = claim_pattern(base_subject, base_predicate, base_object, root_subject, path_predicates, base_object_content)
    return false if claim.nil?

    source_where = ""
    if source.present?
      source_term = parse_ntriples_term(source)
      return false unless source_term&.uri?
      source_where = "#{claim[:quoted]} ?source_predicate #{source_term.to_ntriples} .\n" \
                     "VALUES ?source_predicate { prov:wasDerivedFrom prov:hadPrimarySource }"
    end

    activity, activity_subs = activity_substitutions("undeprecate", agent)
    sparql = SparqlLoader.load_with('entity_model/undeprecate_statement', activity_subs.merge(claim_substitutions(claim)).merge(
      '# SOURCE_WHERE_PLACEHOLDER' => source_where,
      '# ACTIVITY_COMMENT_INSERT_PLACEHOLDER' => activity_comment(activity, ["Undid the deprecation of #{claim[:description]}"])
    ))

    artsdata_update_client.update(sparql) ? true : false
  rescue => e
    puts "Error undoing statement deprecation: #{e.message}"
    false
  end

  def construct_turtle(sparql, sparql_endpoint = nil)
    if sparql_endpoint == "wikidata"
      begin
        @@wikidata_client ||= WikidataSparqlService.client
        # Wrap the query in a Timeout to ensure it doesn't hang indefinitely
        solutions = Timeout.timeout(WIKIDATA_QUERY_TIMEOUT) do
          @@wikidata_client.query(sparql)
        end
        graph = RDF::Graph.new
        solutions.each do |solution|
          graph << RDF::Statement.new(solution.subject, solution.predicate, solution.object)
        end
        graph
      rescue Timeout::Error => e
        @errors << "Wikidata query timeout: #{e.message}"
        RDF::Graph.new
      rescue StandardError => e
        @errors << "Unexpected error querying Wikidata: #{e.message}"
        RDF::Graph.new
      end
    else
      response = artsdata_client.execute_construct_turtle_star_sparql(sparql)
      if response[:code] == 200
        RDF::Graph.new do |graph|
          RDF::Turtle::Reader.new(response[:message], rdfstar: true) {|reader| graph << reader}
        end
      else
        @errors << "Failed to construct graph: #{response[:message]}"
        RDF::Graph.new
      end
    end
  end


  def load_graph(language = "en")
    sparql =  SparqlLoader.load('load_rdfstar_graph', [
                  'entity_uri_placeholder', self.entity_uri,
                  'locale_placeholder' , language
                ])
    @graph = construct_turtle(sparql)
  end

  # Whether the URI appears as the object of any statement, e.g. a Wikidata
  # item linked by schema:sameAs or a venue website in schema:url. With an
  # empty load_graph (no statements about it as subject), this tells a URI
  # Artsdata only references from one it has never seen. A URI that isn't a
  # valid IRI can't be in the graph; any query error counts as referenced,
  # so a GraphDB problem never hides a real page.
  def referenced_as_object?
    uri = RDF::URI.new(entity_uri)
    return false unless uri.valid?

    ArtsdataGraph::SparqlService.client.query("ASK { ?s ?p #{uri.to_ntriples} }") == true
  rescue StandardError => e
    Rails.logger.warn("referenced_as_object? failed for #{entity_uri}: #{e.message}")
    true
  end

  def graph_uri
    return @graph_uri if @graph_uri.present?
    
    # check if in graph already
    @graph_uri = @graph.query([RDF::URI(self.entity_uri), RDF::Vocab::SCHEMA.isPartOf, nil]).objects&.first&.to_s
    return @graph_uri if @graph_uri.present?

    # query artsdata for the graph uri
    sparql = "select ?g where { graph ?g { <#{self.entity_uri}> a ?o } }"
    response = artsdata_client.execute_sparql(sparql)
    @graph_uri =  if response[:code] == 200
                    response.dig(:message, 0, "g", "value")
                  else
                    nil
                  end
    @graph_uri
  end

  def load_graph_without_triple_terms(language = "en")
    sparql =  SparqlLoader.load('load_rdf_graph_without_triple_terms', [
                  'entity_uri_placeholder', self.entity_uri,
                  'locale_placeholder' , language
                ])
   
    response = artsdata_client.execute_construct_turtle_sparql(sparql)

    @graph =  if response[:code] == 200
                graph = RDF::Graph.new
                RDF::Turtle::Reader.new(response[:message]) do |reader|
                  reader.each_statement do |statement|
                    graph << statement
                  end
                end
                graph
              else
                RDF::Graph.new
              end
  end

  def history
    sparql =  <<-SPARQL
      PREFIX schema: <http://schema.org/>
      PREFIX ado: <http://kg.artsdata.ca/ontology/>
      CONSTRUCT {
        ?logEntry schema:dateCreated ?dateCreated ;
            schema:description ?description .
      } 
      WHERE {
        GRAPH ?g {
          ?dataset <http://schema.org/about> <#{self.entity_uri}> ;
            ado:hasActivityLog ?log .
          ?log schema:hasPart ?logEntry .
          ?logEntry schema:dateCreated ?dateCreated ;
            schema:description ?description .
        }
      }
    SPARQL

    construct_turtle(sparql)
  end

  def load_event_nested_entities
    location = @graph.query([RDF::URI(self.entity_uri), RDF::URI("http://schema.org/location"), nil])&.first&.object
    if location && location.uri?
      # load location graph
      place = Entity.new(entity_uri: location.value)
      graph <<  place.load_graph_without_triple_terms
    end
    # load performers
    performers = @graph.query([RDF::URI(self.entity_uri), RDF::URI("http://schema.org/location"), nil])
    performers.each do |p|
      if p.object.uri?
        performer = Entity.new(entity_uri: p.object.value)
        graph << performer.load_graph_without_triple_terms
      end
    end
    # load organizers
    organizers = @graph.query([RDF::URI(self.entity_uri), RDF::URI("http://schema.org/organizer"), nil])
    organizers.each do |o|
      if o.object.uri?
        organizer = Entity.new(entity_uri: o.object.value)
        graph << organizer.load_graph_without_triple_terms
      end
    end
    # load offers
    offers = @graph.query([RDF::URI(self.entity_uri), RDF::URI("http://schema.org/offers"), nil])
    offers.each do |o|
      if o.object.uri?
        offer = Entity.new(entity_uri: o.object.value)
        graph << offer.load_graph_without_triple_terms
      end
    end
    # load EventSeries
    event_series = @graph.query([RDF::URI(self.entity_uri), RDF::URI("http://schema.org/eventSeries"), nil])
    event_series.each do |es|
      if es.object.uri?
        series = Entity.new(entity_uri: es.object.value)
        graph << series.load_graph_without_triple_terms
      end
    end
  end

  def entity_jsonld
    if @graph.count > 0
      JSON.parse(@graph.dump(:jsonld)).first
    else
      [] # return empty array
    end
  end

  private

  def parse_ntriples_term(term, position)
    statement_line = case position
                     when :subject
                       "#{term} <http://example.org/predicate> <http://example.org/object> ."
                     when :predicate
                       "<http://example.org/subject> #{term} <http://example.org/object> ."
                     when :object
                       "<http://example.org/subject> <http://example.org/predicate> #{term} ."
                     end
    RDF::NTriples::Reader.new(StringIO.new(statement_line)).first&.public_send(position)
  rescue StandardError
    nil
  end

  # Resolves a subject that may be a blank node's (request-local, unreferenceable) N-Triples
  # label into either the term itself (when it's a real subject) or a SPARQL variable bound
  # via a join path from root_subject through path_predicates, plus the WHERE-clause lines
  # needed to bind that path. Returns [term_or_var, where_fragment], or nil if subject is a
  # blank node and root_subject/path_predicates don't safely resolve it.
  def resolve_subject_path(subject, root_subject, path_predicates)
    return [subject, ""] unless subject.to_s.starts_with?("_:")
    return nil if root_subject.blank? || root_subject.to_s.starts_with?("_:") || path_predicates.blank?

    lines = []
    current = root_subject
    path_predicates.each_with_index do |predicate, i|
      var = "?bnode_path_#{i}"
      lines << "#{current} #{predicate} #{var} ."
      current = var
    end
    [current, lines.join("\n")]
  end

  # Parse one N-Triples term from user input and return it as an RDF term, or nil. Callers write
  # the term back out with #to_ntriples, so anything after the term is dropped and can't reach
  # the SPARQL.
  def parse_ntriples_term(value)
    return nil if value.blank?
    RDF::NTriples::Reader.parse_object(value.to_s.strip)
  rescue StandardError
    nil
  end

  # The parts of deprecate/undeprecate_statement's SPARQL that identify the claim
  # << subject predicate object >> in the core graph, or nil if the input is invalid.
  # A blank-node subject becomes the end of a path from its root (see resolve_subject_path),
  # and a blank-node object stays the variable ?OBJECT_PLACEHOLDER, bound by its content.
  def claim_pattern(base_subject, base_predicate, base_object, root_subject, path_predicates, base_object_content)
    return nil unless valid_graph_uri?(entity_uri)

    subject = parse_ntriples_term(base_subject)
    predicate = parse_ntriples_term(base_predicate)
    object = parse_ntriples_term(base_object)
    return nil unless subject && predicate&.uri? && object
    return nil if subject.literal?

    if subject.node?
      root = parse_ntriples_term(root_subject)
      return nil unless root&.uri?
      paths = Array(path_predicates).map { |p| parse_ntriples_term(p) }
      return nil if paths.empty? || !paths.all? { |p| p&.uri? }
      subject_term, path_where = resolve_subject_path(subject.to_ntriples, root.to_ntriples, paths.map(&:to_ntriples))
    else
      subject_term, path_where = subject.to_ntriples, ""
    end

    content = []
    if object.node?
      Array(base_object_content).each do |pair|
        statement = RDF::NTriples::Reader.new("_:content #{pair} .", validate: true).first
        return nil if statement.nil?
        next if statement.object.node? # nested blank nodes can't be matched by label either
        content << [statement.predicate, statement.object]
      end
    end
    object_term = object.node? ? "?OBJECT_PLACEHOLDER" : object.to_ntriples

    {
      subject: subject_term,
      predicate: predicate.to_ntriples,
      object: object.node? ? nil : object_term,
      path_where: path_where,
      content_where: content.map { |p, o| "?OBJECT_PLACEHOLDER #{p.to_ntriples} #{o.to_ntriples} ." }.join("\n"),
      quoted: "<<#{subject_term} #{predicate.to_ntriples} #{object_term}>>",
      description: if object.node?
                     "#{predicate} [#{content.map { |p, o| "#{p} #{o.to_ntriples}" }.join('; ')}]"
                   else
                     "#{predicate} #{object.to_ntriples}"
                   end
    }
  rescue StandardError
    nil
  end

  # The prov:Activity logged for a deprecate/undeprecate under <entity>_dataset, the same way
  # artsdata-api logs a refresh (see history_logs.sparql): <entity>_<action>_<timestamp>.
  def activity_substitutions(action, agent)
    timestamp = Time.now.utc.iso8601(3) # milliseconds, so two changes in the same second get two activities
    activity = RDF::URI("#{entity_uri}_#{action}_#{timestamp}")
    agent_uri = valid_agent_uri?(agent) ? RDF::URI(agent) : nil
    [activity, {
      '<DATASET_PLACEHOLDER>' => RDF::URI("#{entity_uri}_dataset").to_ntriples,
      '<ACTIVITY_PLACEHOLDER>' => activity.to_ntriples,
      'TIMESTAMP_PLACEHOLDER' => timestamp,
      '# AGENT_INSERT_PLACEHOLDER' => agent_uri ? "#{activity.to_ntriples} prov:wasAssociatedWith #{agent_uri.to_ntriples} ." : ""
    }]
  end

  # The claim's parts (see claim_pattern). A blank-node object isn't substituted: it stays the
  # variable ?OBJECT_PLACEHOLDER, bound by its content.
  def claim_substitutions(claim)
    substitutions = {
      '# PATH_WHERE_PLACEHOLDER' => claim[:path_where],
      '<SUBJECT_PLACEHOLDER>' => claim[:subject],
      '<PREDICATE_PLACEHOLDER>' => claim[:predicate],
      '# OBJECT_CONTENT_WHERE_PLACEHOLDER' => claim[:content_where]
    }
    substitutions['?OBJECT_PLACEHOLDER'] = claim[:object] if claim[:object]
    substitutions
  end

  def activity_comment(activity, lines)
    "#{activity.to_ntriples} rdfs:comment #{RDF::Literal.new(lines.join("\n")).to_ntriples} ."
  end

  def valid_agent_uri?(value)
    parsed = URI.parse(value.to_s)
    parsed.is_a?(URI::HTTP) && parsed.host.present?
  rescue URI::InvalidURIError
    false
  end

  def valid_graph_uri?(value)
    parsed = URI.parse(value.to_s)
    parsed.is_a?(URI::HTTP) && parsed.host.present? &&
      value.start_with?("http://kg.artsdata.ca/", "https://kg.artsdata.ca/")
  rescue URI::InvalidURIError
    false
  end

  def artsdata_client
    @@artsdata_client ||= ArtsdataGraph::V2::Client.new(
        graph_repository: Rails.application.config.graph_repository, 
        api_endpoint: Rails.application.config.graph_api_endpoint)
  end

  def artsdata_update_client
    @@artsdata_update_client ||= ArtsdataGraph::SparqlService.update_client
  end
end