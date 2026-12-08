require "test_helper"

class EntityControllerTest < ActionDispatch::IntegrationTest
  setup do
    # Entity#artsdata_update_client memoizes on a class variable, so it must be
    # cleared between tests or a later test would reuse an earlier test's mock.
    Entity.send(:class_variable_set, :@@artsdata_update_client, nil) if Entity.class_variable_defined?(:@@artsdata_update_client)

    @mock_update_client = mock("sparql_update_client")
    ArtsdataGraph::SparqlService.stubs(:update_client).returns(@mock_update_client)
    EntityController.any_instance.stubs(:session).returns(
      { "teams" => [{ "10808270" => "Artsdata Admins" }] }.with_indifferent_access
    )
  end

  test "show raises a clear parameter-missing error instead of NoMethodError when uri param is missing" do
    assert_raises(ActionController::ParameterMissing) do
      get entity_path
    end
  end

  test "date_modified links the modified date to the _dataset resource on the entity page of the current host" do
    uri = "http://kg.artsdata.ca/resource/K23-3076"
    Entity.any_instance.stubs(:date_modified).returns(Time.zone.parse("2024-08-25T05:55:40.492Z"))

    get entity_date_modified_path(uri: uri), headers: { "Turbo-Frame" => "date-modified" }

    assert_response :success
    assert_select "turbo-frame#date-modified a[href=?]", entity_path(uri: "#{uri}_dataset")
    assert_select "turbo-frame#date-modified time[datetime='2024-08-25T05:55:40Z']"
    assert_select "turbo-frame#date-modified a", text: /Revisions/
  end

  test "date_modified formats the date in French" do
    Entity.any_instance.stubs(:date_modified).returns(Time.zone.parse("2024-08-25T05:55:40.492Z"))

    get entity_date_modified_path(locale: :fr, uri: "http://kg.artsdata.ca/resource/K23-3076"), headers: { "Turbo-Frame" => "date-modified" }

    assert_response :success
    assert_select "turbo-frame#date-modified small", text: /25 août 2024/
  end

  test "date_modified falls back to the generated date without a revisions link" do
    uri = "http://kg.artsdata.ca/resource/K23-300"
    Entity.any_instance.stubs(:date_modified).returns(nil)
    Entity.any_instance.stubs(:date_generated).returns(Time.zone.parse("2023-05-02T17:58:22.150Z"))

    get entity_date_modified_path(uri: uri), headers: { "Turbo-Frame" => "date-modified" }

    assert_response :success
    assert_select "turbo-frame#date-modified small", text: /Created:/
    assert_select "turbo-frame#date-modified time[datetime='2023-05-02T17:58:22Z']"
    assert_select "turbo-frame#date-modified a[href=?]", entity_path(uri: "#{uri}_dataset")
    assert_select "turbo-frame#date-modified a", text: /Revisions/, count: 0
  end

  test "date_modified renders nothing when there is no date" do
    Entity.any_instance.stubs(:date_modified).returns(nil)
    Entity.any_instance.stubs(:date_generated).returns(nil)

    get entity_date_modified_path(uri: "http://kg.artsdata.ca/resource/K23-300"), headers: { "Turbo-Frame" => "date-modified" }

    assert_response :success
    assert_select "turbo-frame#date-modified small", count: 0
    assert_select "turbo-frame#date-modified a", count: 0
  end

  test "date_modified does not query non-Artsdata entities" do
    Entity.any_instance.expects(:date_modified).never

    get entity_date_modified_path(uri: "http://example.org/thing"), headers: { "Turbo-Frame" => "date-modified" }

    assert_response :success
    assert_select "turbo-frame#date-modified a", count: 0
  end

  test "unsupported_claims renders an error inside the frame instead of going blank on failure" do
    uri = "http://kg.artsdata.ca/resource/K23-300"
    Entity.any_instance.stubs(:load_claims).raises(StandardError, "boom")

    get entity_unsupported_claims_path(uri: uri), headers: { "Turbo-Frame" => "unsupported-claims" }

    assert_response :success
    assert_select "turbo-frame#unsupported-claims .text-danger", text: /Could not load: boom/
  end

  test "delete_statement redirects with notice on success" do
    @mock_update_client.stubs(:update).returns(true)

    delete delete_entity_statement_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      predicate_ntriples: "<http://schema.org/name>",
      object_ntriples: "\"Sample name\"@en"
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Deleted statement/, flash[:notice])
  end

  test "delete_statement redirects with alert on invalid graph uri" do
    @mock_update_client.expects(:update).never

    delete delete_entity_statement_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "javascript:alert(1)",
      subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      predicate_ntriples: "<http://schema.org/name>",
      object_ntriples: "\"Sample name\"@en"
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Could not delete statement/, flash[:alert])
  end

  test "delete_statement SPARQL should be syntactically valid after substitution" do
    sparql = SparqlLoader.load(
      "entity_model/delete_statement",
      [
        "GRAPH_NAME_URI_PLACEHOLDER", "http://kg.artsdata.ca/graph/test",
        "# PATH_WHERE_PLACEHOLDER", "",
        "<SUBJECT_PLACEHOLDER>", "<http://kg.artsdata.ca/resource/K23-300>",
        "<PREDICATE_PLACEHOLDER>", "<http://schema.org/name>",
        "# OBJECT_CASCADE_DELETE_PLACEHOLDER", "",
        "# OBJECT_CASCADE_WHERE_PLACEHOLDER", "",
        "?OBJECT_PLACEHOLDER", "\"Sample name\"@en"
      ]
    )

    assert_nothing_raised do
      SPARQL::Grammar.parse(sparql, update: true)
    end
  end

  test "delete_statement redirects with notice when subject is a blank node resolved via a path" do
    @mock_update_client.stubs(:update).returns(true)

    delete delete_entity_statement_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      subject_ntriples: "_:b0",
      predicate_ntriples: "<http://schema.org/postalCode>",
      object_ntriples: "\"H2X 1Y2\"",
      root_subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      path_predicates: ["<http://schema.org/address>"]
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Deleted statement/, flash[:notice])
  end

  test "delete_statement redirects with alert when subject is a blank node without a path" do
    @mock_update_client.expects(:update).never

    delete delete_entity_statement_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      subject_ntriples: "_:b0",
      predicate_ntriples: "<http://schema.org/postalCode>",
      object_ntriples: "\"H2X 1Y2\""
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Could not delete statement/, flash[:alert])
  end

  test "delete_statement redirects with notice when object is a blank node" do
    @mock_update_client.stubs(:update).returns(true)

    delete delete_entity_statement_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      predicate_ntriples: "<http://schema.org/address>",
      object_ntriples: "_:b0"
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Deleted statement/, flash[:notice])
  end

  test "delete_statement redirects with notice when both subject and object are blank nodes" do
    @mock_update_client.stubs(:update).returns(true)

    delete delete_entity_statement_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      subject_ntriples: "_:b0",
      predicate_ntriples: "<http://schema.org/geo>",
      object_ntriples: "_:b1",
      root_subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      path_predicates: ["<http://schema.org/address>"]
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Deleted statement/, flash[:notice])
  end

  test "statement_objects partial should include conditional statement delete form" do
    partial = File.read(Rails.root.join("app/views/application/_statement_objects.html.erb"))
    assert_includes partial, "local_assigns[:graph_name_uri].present?"
    assert_includes partial, "local_assigns[:triple_inverted]"
    assert_includes partial, "delete_entity_statement_path"
    assert_includes partial, "submit->confirm#confirm"
    assert_includes partial, "triple.subject.node?"
    assert_includes partial, "root_subject_ntriples"
    assert_includes partial, "path_predicates[]"
  end

  test "update_statement_rank redirects with notice on success" do
    @mock_update_client.stubs(:update).returns(true)

    patch update_entity_statement_rank_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      base_subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      base_predicate_ntriples: "<http://schema.org/name>",
      base_object_ntriples: "\"Sample name\"@en",
      old_predicate_ntriples: "<http://www.w3.org/ns/prov#wasDerivedFrom>",
      new_predicate_ntriples: "<http://www.w3.org/ns/prov#hadPrimarySource>",
      annotation_object_ntriples: "<http://kg.artsdata.ca/graph/source1>"
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Updated statement rank/, flash[:notice])
  end

  test "update_statement_rank redirects with alert on invalid graph uri" do
    @mock_update_client.expects(:update).never

    patch update_entity_statement_rank_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "javascript:alert(1)",
      base_subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      base_predicate_ntriples: "<http://schema.org/name>",
      base_object_ntriples: "\"Sample name\"@en",
      old_predicate_ntriples: "<http://www.w3.org/ns/prov#wasDerivedFrom>",
      new_predicate_ntriples: "<http://www.w3.org/ns/prov#hadPrimarySource>",
      annotation_object_ntriples: "<http://kg.artsdata.ca/graph/source1>"
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Could not update statement rank/, flash[:alert])
  end

  test "update_statement_rank SPARQL should be syntactically valid after substitution" do
    sparql = SparqlLoader.load(
      "entity_model/update_statement_rank",
      [
        "GRAPH_NAME_URI_PLACEHOLDER", "http://kg.artsdata.ca/graph/test",
        "# PATH_WHERE_PLACEHOLDER", "",
        "<BASE_SUBJECT_PLACEHOLDER>", "<http://kg.artsdata.ca/resource/K23-300>",
        "<BASE_PREDICATE_PLACEHOLDER>", "<http://schema.org/name>",
        "<BASE_OBJECT_PLACEHOLDER>", "\"Sample name\"@en",
        "<OLD_PREDICATE_PLACEHOLDER>", "<http://www.w3.org/ns/prov#wasDerivedFrom>",
        "<NEW_PREDICATE_PLACEHOLDER>", "<http://www.w3.org/ns/prov#hadPrimarySource>",
        "<ANNOTATION_OBJECT_PLACEHOLDER>", "<http://kg.artsdata.ca/graph/source1>"
      ]
    )

    assert_nothing_raised do
      SPARQL::Grammar.parse(sparql, update: true)
    end
  end

  test "update_statement_rank redirects with notice when base subject is a blank node resolved via a path" do
    @mock_update_client.stubs(:update).returns(true)

    patch update_entity_statement_rank_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      base_subject_ntriples: "_:b0",
      base_predicate_ntriples: "<http://schema.org/postalCode>",
      base_object_ntriples: "\"H2X 1Y2\"",
      old_predicate_ntriples: "<http://www.w3.org/ns/prov#wasDerivedFrom>",
      new_predicate_ntriples: "<http://www.w3.org/ns/prov#hadPrimarySource>",
      annotation_object_ntriples: "<http://kg.artsdata.ca/graph/source1>",
      root_subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      path_predicates: ["<http://schema.org/address>"]
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Updated statement rank/, flash[:notice])
  end

  test "update_statement_rank redirects with alert when base subject is a blank node without a path" do
    @mock_update_client.expects(:update).never

    patch update_entity_statement_rank_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      base_subject_ntriples: "_:b0",
      base_predicate_ntriples: "<http://schema.org/postalCode>",
      base_object_ntriples: "\"H2X 1Y2\"",
      old_predicate_ntriples: "<http://www.w3.org/ns/prov#wasDerivedFrom>",
      new_predicate_ntriples: "<http://www.w3.org/ns/prov#hadPrimarySource>",
      annotation_object_ntriples: "<http://kg.artsdata.ca/graph/source1>"
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Could not update statement rank/, flash[:alert])
  end

  test "update_statement_rank redirects with notice when base object is a blank node" do
    @mock_update_client.stubs(:update).returns(true)

    patch update_entity_statement_rank_path, params: {
      entity_uri: "http://kg.artsdata.ca/resource/K23-300",
      graph_name_uri: "http://kg.artsdata.ca/graph/test",
      base_subject_ntriples: "<http://kg.artsdata.ca/resource/K23-300>",
      base_predicate_ntriples: "<http://schema.org/address>",
      base_object_ntriples: "_:b0",
      old_predicate_ntriples: "<http://www.w3.org/ns/prov#wasDerivedFrom>",
      new_predicate_ntriples: "<http://www.w3.org/ns/prov#hadPrimarySource>",
      annotation_object_ntriples: "<http://kg.artsdata.ca/graph/source1>"
    }

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K23-300")
    assert_match(/Updated statement rank/, flash[:notice])
  end

  test "annotations partial should include conditional rank and delete menu" do
    partial = File.read(Rails.root.join("app/views/application/_annotations.html.erb"))
    assert_includes partial, "local_assigns[:graph_name_uri].present?"
    assert_includes partial, "update_entity_statement_rank_path"
    assert_includes partial, "delete_entity_statement_path"
    assert_includes partial, "Normal rank"
    assert_includes partial, "Primary rank"
    assert_includes partial, "fa-ellipsis-vertical"
    assert_includes partial, "annotation-menu-toggle"
    assert_includes partial, "annotation-menu"
    assert_includes partial, 'data-bs-popper-config=\'{"strategy": "fixed"}\''
    assert_includes partial, "true_base_subject.node?"
    assert_includes partial, "root_subject_ntriples"
    assert_includes partial, "path_predicates[]"
    assert_includes partial, "annotations_editable"
    assert_includes partial, "local_assigns[:triple_inverted]"
    assert_includes partial, "true_base_subject"
    assert_includes partial, "true_base_object"
  end

  # Mirrors app/views/entity/authorized_external_identifiers.html.erb and
  # load_authorized_external_identifiers.sparql: the WHERE clause matches the true stored
  # direction (?s schema:sameAs ?o), but the CONSTRUCT swaps it to (entity schema:sameAs
  # external) for display, and swaps the annotation's own reified subject to match. The
  # first-level annotation itself (e.g. wasDerivedFrom) must still be deletable there — its
  # delete form must target the TRUE (un-swapped) base subject/object, not the displayed one.
  test "annotation delete under a triple_inverted view targets the true (un-swapped) reified subject" do
    graph_uri = RDF::URI("http://kg.artsdata.ca/core")
    entity_uri = RDF::URI("http://kg.artsdata.ca/resource/K23-300")
    external_uri = RDF::URI("http://www.wikidata.org/entity/Q1")
    same_as = RDF::URI("http://schema.org/sameAs")
    was_derived_from = RDF::URI("http://www.w3.org/ns/prov#wasDerivedFrom")
    source = RDF::URI("http://kg.artsdata.ca/graph/source1")

    # the REAL data as actually stored in GraphDB (true direction: external sameAs entity)
    real_repository = RDF::Repository.new
    real_base_statement = RDF::Statement(external_uri, same_as, entity_uri)
    real_repository.insert(RDF::Statement(external_uri, same_as, entity_uri, graph_name: graph_uri))
    real_repository.insert(RDF::Statement(real_base_statement, was_derived_from, source, graph_name: graph_uri))

    # the LOCAL in-memory graph as CONSTRUCTed for display: swapped to entity-as-subject
    local_graph = RDF::Graph.new
    swapped_base_statement = RDF::Statement(entity_uri, same_as, external_uri)
    local_graph << RDF::Statement(entity_uri, same_as, external_uri)
    local_graph << RDF::Statement(swapped_base_statement, was_derived_from, source)

    entity = Entity.new(entity_uri: entity_uri.to_s)
    entity.graph = local_graph

    html = ApplicationController.render(
      partial: "application/statement_objects",
      locals: {
        triples: local_graph.query([entity_uri, nil, nil]),
        graph: local_graph,
        graph_name_uri: graph_uri.to_s,
        triple_inverted: true,
      },
      assigns: { entity: entity }
    )

    assert_includes html, "annotation-menu-toggle"

    annotation_delete_form = html.scan(/<form.*?<\/form>/m).find { |f| f.include?("Delete this annotation?") }
    assert annotation_delete_form, "expected the annotation's own delete form to be present"

    extract = ->(name) {
      match = annotation_delete_form.match(/name="#{name}"[^>]*value="([^"]*)"/)
      match && CGI.unescapeHTML(match[1])
    }

    # the true, un-swapped base subject/object: external as subject, entity as object
    assert_equal external_uri.to_ntriples, extract.call("subject_ntriples")
    assert_equal entity_uri.to_ntriples, extract.call("base_object_ntriples")

    entity.define_singleton_method(:artsdata_update_client) do
      Struct.new(:repository) { def update(sparql) = SPARQL::Grammar.parse(sparql, update: true).execute(repository) || true }.new(real_repository)
    end

    result = entity.delete_statement(
      graph_name_uri: graph_uri.to_s,
      subject: extract.call("subject_ntriples"),
      predicate: extract.call("predicate_ntriples"),
      object: extract.call("object_ntriples"),
      base_predicate: extract.call("base_predicate_ntriples"),
      base_object: extract.call("base_object_ntriples")
    )

    assert result
    refute real_repository.has_statement?(RDF::Statement(real_base_statement, was_derived_from, source, graph_name: graph_uri))
    assert real_repository.has_statement?(RDF::Statement(external_uri, same_as, entity_uri, graph_name: graph_uri))
  end

  test "delete icon for a nested annotation-value property stays enabled and forwards even when the containing view is triple_inverted" do
    graph_uri = RDF::URI("http://kg.artsdata.ca/graph/test")
    subject = RDF::URI("http://kg.artsdata.ca/resource/K23-300")
    predicate = RDF::URI("http://schema.org/sameAs")
    object = RDF::URI("http://www.wikidata.org/entity/Q1")

    graph = RDF::Graph.new
    graph << RDF::Statement(subject, predicate, object)
    base_statement = RDF::Statement(subject, predicate, object)

    # an annotation whose own value is a blank node with its own nested property, e.g.
    # <<subject sameAs object>> ann:recordedBy [ ann:date "2024-01-01" ]
    recorded_by = RDF::Node.new
    graph << RDF::Statement(base_statement, RDF::URI("http://ann/recordedBy"), recorded_by)
    graph << RDF::Statement(recorded_by, RDF::URI("http://ann/date"), RDF::Literal("2024-01-01"))

    entity = Entity.new(entity_uri: subject.to_s)
    entity.graph = graph

    html = ApplicationController.render(
      partial: "application/statement_objects",
      locals: {
        triples: graph.query([subject, nil, nil]),
        graph: graph,
        graph_name_uri: graph_uri.to_s,
        triple_inverted: true,
      },
      assigns: { entity: entity }
    )

    # the annotation's own action menu is now also enabled (see the test above)...
    assert_includes html, "annotation-menu-toggle"
    # ...and the nested blank-node property's delete form must still be present and forward
    assert_includes html, "http://ann/date"
    assert_match(/subject_ntriples.*value="_:/, html)
    assert_match(/name="triple_inverted".*value="false"/, html)
  end

  # Mirrors app/views/entity/authorized_external_identifiers.html.erb and
  # load_authorized_external_identifiers.sparql: the WHERE clause matches the true stored
  # direction (?s schema:sameAs ?o), but the CONSTRUCT swaps it to (entity schema:sameAs
  # external) for display, and swaps the annotation's own reified subject to match. A nested
  # annotation-value property (e.g. ann:recordedBy [ ann:date "..." ]) reuses the same blank
  # node either way, so its delete form's root_subject_ntriples must be rebuilt from the TRUE
  # (un-swapped) direction, or it won't match anything in the real graph.
  test "delete for a nested annotation-value property under a triple_inverted view targets the true (un-swapped) reified subject" do
    graph_uri = RDF::URI("http://kg.artsdata.ca/core")
    entity_uri = RDF::URI("http://kg.artsdata.ca/resource/K23-300")
    external_uri = RDF::URI("http://www.wikidata.org/entity/Q1")
    same_as = RDF::URI("http://schema.org/sameAs")
    recorded_by = RDF::URI("http://ann/recordedBy")
    date_predicate = RDF::URI("http://ann/date")

    # the REAL data as actually stored in GraphDB (true direction: external sameAs entity)
    real_repository = RDF::Repository.new
    recorded_by_bnode = RDF::Node.new
    real_base_statement = RDF::Statement(external_uri, same_as, entity_uri)
    real_repository.insert(RDF::Statement(external_uri, same_as, entity_uri, graph_name: graph_uri))
    real_repository.insert(RDF::Statement(real_base_statement, recorded_by, recorded_by_bnode, graph_name: graph_uri))
    real_repository.insert(RDF::Statement(recorded_by_bnode, date_predicate, RDF::Literal("2024-01-01"), graph_name: graph_uri))

    # the LOCAL in-memory graph as CONSTRUCTed for display: swapped to entity-as-subject, the
    # nested blank node is reused as-is (it's never part of the swap)
    local_graph = RDF::Graph.new
    swapped_base_statement = RDF::Statement(entity_uri, same_as, external_uri)
    local_graph << RDF::Statement(entity_uri, same_as, external_uri)
    local_graph << RDF::Statement(swapped_base_statement, recorded_by, recorded_by_bnode)
    local_graph << RDF::Statement(recorded_by_bnode, date_predicate, RDF::Literal("2024-01-01"))

    entity = Entity.new(entity_uri: entity_uri.to_s)
    entity.graph = local_graph

    html = ApplicationController.render(
      partial: "application/statement_objects",
      locals: {
        triples: local_graph.query([entity_uri, nil, nil]),
        graph: local_graph,
        graph_name_uri: graph_uri.to_s,
        triple_inverted: true,
      },
      assigns: { entity: entity }
    )

    nested_form = html.scan(/<form.*?<\/form>/m).find { |f| f.include?("root_subject_ntriples") }
    assert nested_form, "expected a delete form with root_subject_ntriples for the nested property"

    extract = ->(name) {
      match = nested_form.match(/name="#{name}"[^>]*value="([^"]*)"/)
      match && CGI.unescapeHTML(match[1])
    }

    # the true, un-swapped reified subject: <<external sameAs entity>>, not <<entity sameAs external>>
    assert_equal "<<#{external_uri.to_ntriples} #{same_as.to_ntriples} #{entity_uri.to_ntriples}>>", extract.call("root_subject_ntriples")

    entity.define_singleton_method(:artsdata_update_client) do
      Struct.new(:repository) { def update(sparql) = SPARQL::Grammar.parse(sparql, update: true).execute(repository) || true }.new(real_repository)
    end

    result = entity.delete_statement(
      graph_name_uri: graph_uri.to_s,
      subject: extract.call("subject_ntriples"),
      predicate: extract.call("predicate_ntriples"),
      object: extract.call("object_ntriples"),
      triple_inverted: extract.call("triple_inverted"),
      root_subject: extract.call("root_subject_ntriples"),
      path_predicates: nested_form.scan(/name="path_predicates\[\]"[^>]*value="([^"]*)"/).flatten.map { |v| CGI.unescapeHTML(v) }
    )

    assert result
    refute real_repository.has_statement?(RDF::Statement(recorded_by_bnode, date_predicate, RDF::Literal("2024-01-01"), graph_name: graph_uri))
    assert real_repository.has_statement?(RDF::Statement(real_base_statement, recorded_by, recorded_by_bnode, graph_name: graph_uri))
    assert real_repository.has_statement?(RDF::Statement(external_uri, same_as, entity_uri, graph_name: graph_uri))
  end

  test "a prov:wasGeneratedBy annotation object renders as a dereference card, not plain text" do
    subject = RDF::URI("http://kg.artsdata.ca/resource/K23-300")
    predicate = RDF::URI("http://schema.org/name")
    object = RDF::Literal("Sample")
    activity = RDF::URI("http://kg.artsdata.ca/activity/A1")

    graph = RDF::Graph.new
    graph << RDF::Statement(subject, predicate, object)
    base_statement = RDF::Statement(subject, predicate, object)
    graph << RDF::Statement(base_statement, RDF::URI("http://www.w3.org/ns/prov#wasGeneratedBy"), activity)

    entity = Entity.new(entity_uri: subject.to_s)
    entity.graph = graph

    html = ApplicationController.render(
      partial: "application/statement_objects",
      locals: {
        triples: graph.query([subject, nil, nil]),
        graph: graph,
        graph_name_uri: "http://kg.artsdata.ca/graph/test",
      },
      assigns: { entity: entity }
    )

    assert_includes html, "/dereference/card?"
    assert_includes html, CGI.escape(activity.to_s)
  end

  test "annotations partial should dereference prov:wasGeneratedBy annotation objects" do
    partial = File.read(Rails.root.join("app/views/application/_annotations.html.erb"))
    assert_includes partial, "http://www.w3.org/ns/prov#wasGeneratedBy"
    assert_includes partial, "was_generated_by"
    assert_includes partial, "dereference_card_path"
    assert_includes partial, "auto_dereference"
  end

  test "refresh dropdown does not query external identifiers when rendered; a lazy turbo-frame loads them" do
    uri = "http://kg.artsdata.ca/resource/K1"
    Entity.any_instance.expects(:load_authorized_external_identifiers).never

    html = EntityController.render(partial: "entity/refresh_dropdown", locals: { entity: Entity.new(entity_uri: uri) })

    frame = Nokogiri::HTML5.fragment(html).at_css("turbo-frame#refresh-sources")
    assert_equal "lazy", frame["loading"]
    assert_equal entity_refresh_sources_path(uri: uri), frame["src"]
  end

  test "refresh_sources renders one refresh item per external identifier" do
    uri = "http://kg.artsdata.ca/resource/K1"
    source = "http://www.wikidata.org/entity/Q1"
    Entity.any_instance.stubs(:load_authorized_external_identifiers)
    Entity.any_instance.stubs(:graph).returns(
      RDF::Graph.new << RDF::Statement(RDF::URI(uri), RDF::URI("http://schema.org/sameAs"), RDF::URI(source))
    )

    get entity_refresh_sources_path(uri: uri), headers: { "Turbo-Frame" => "refresh-sources" }

    assert_response :success
    assert_select "turbo-frame#refresh-sources a.dropdown-item[data-refresh-entity-source-param=?]", source
  end

  test "show answers an unknown external URI with a noindex 404 for anonymous visitors" do
    Entity.any_instance.stubs(:construct_turtle).returns(RDF::Graph.new)
    Entity.any_instance.expects(:referenced_as_object?).returns(false)

    get entity_path(uri: "https://linkypay.com/BNCZj")

    assert_response :not_found
    assert_equal "noindex", response.headers["X-Robots-Tag"]
    assert_select "h1", I18n.t("entity.unknown_external.title")
    # The nav bar's own frame stays; none of the entity page's SPARQL-backed frames load.
    assert_select "turbo-frame#source-graph-info, turbo-frame#reverse-statements, turbo-frame#date-modified", count: 0
    assert_select "a[href^='https://linkypay.com']", count: 0
  end

  test "show renders the normal page for an external URI Artsdata references as an object" do
    Entity.any_instance.stubs(:construct_turtle).returns(RDF::Graph.new)
    Entity.any_instance.stubs(:referenced_as_object?).returns(true)

    get entity_path(uri: "http://www.wikidata.org/entity/Q1")

    assert_response :success
    assert_select "turbo-frame#reverse-statements"
  end

  test "show renders the normal page for signed-in users even when the URI is unknown" do
    EntityController.any_instance.stubs(:user_signed_in?).returns(true)
    Entity.any_instance.stubs(:construct_turtle).returns(RDF::Graph.new)
    Entity.any_instance.expects(:referenced_as_object?).never

    get entity_path(uri: "https://linkypay.com/BNCZj")

    assert_response :success
  end

  test "show does not 404 when the graph failed to load" do
    Entity.any_instance.stubs(:construct_turtle).returns(RDF::Graph.new)
    Entity.any_instance.stubs(:errors).returns(["Failed to construct graph: timeout"])
    Entity.any_instance.expects(:referenced_as_object?).never

    get entity_path(uri: "https://example.org/event/1")

    assert_response :success
  end

  # --- Deprecating a claim (wikibase:DeprecatedRank) ---

  DEPRECATE_PARAMS = {
    entity_uri: "http://kg.artsdata.ca/resource/K5-1166",
    graph_name_uri: "http://kg.artsdata.ca/core",
    base_subject_ntriples: "<http://kg.artsdata.ca/resource/K5-1166>",
    base_predicate_ntriples: "<http://schema.org/hasOccupation>",
    base_object_ntriples: "\"Humouriste\"",
    annotation_object_ntriples: "<http://kg.artsdata.ca/resource/source1>",
    reason_uri: "http://www.wikidata.org/entity/Q41755623"
  }.freeze

  test "deprecate_statement saves the rank, refreshes the entity and redirects with a notice" do
    @mock_update_client.expects(:update).with { |sparql| sparql.include?("wikibase:DeprecatedRank") && sparql.include?("rdfs:comment \"Not this one\"@fr") }.returns(true)
    ArtsdataMaintenanceService.expects(:refresh_entity).with("http://kg.artsdata.ca/resource/K5-1166", publisher: nil).returns(nil)

    patch deprecate_entity_statement_path, params: DEPRECATE_PARAMS.merge(note: "Not this one", note_language: "fr")

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K5-1166")
    assert_equal "Deprecated the claim (Wrong value).", flash[:notice]
    assert_nil flash[:alert]
  end

  test "deprecate_statement without a note writes no rdfs:comment on the claim" do
    # the activity's comment in the logs graph is the only rdfs:comment literal
    @mock_update_client.expects(:update).with { |sparql| sparql.scan('rdfs:comment "').size == 1 }.returns(true)
    ArtsdataMaintenanceService.stubs(:refresh_entity).returns(nil)

    patch deprecate_entity_statement_path, params: DEPRECATE_PARAMS.merge(note: "   ")

    assert_match(/Deprecated the claim/, flash[:notice])
  end

  test "deprecate_statement rejects a missing or unknown reason" do
    @mock_update_client.expects(:update).never
    ArtsdataMaintenanceService.expects(:refresh_entity).never

    patch deprecate_entity_statement_path, params: DEPRECATE_PARAMS.except(:reason_uri)
    assert_equal "Choose a reason to deprecate the claim.", flash[:alert]

    patch deprecate_entity_statement_path, params: DEPRECATE_PARAMS.merge(reason_uri: "http://www.wikidata.org/entity/Q1")
    assert_equal "Choose a reason to deprecate the claim.", flash[:alert]
  end

  test "deprecate_statement only writes to the core graph" do
    @mock_update_client.expects(:update).never

    patch deprecate_entity_statement_path, params: DEPRECATE_PARAMS.merge(graph_name_uri: "http://kg.artsdata.ca/graph/test")

    assert_equal "Could not deprecate the claim.", flash[:alert]
  end

  test "deprecate_statement keeps the rank and warns when the refresh fails" do
    @mock_update_client.stubs(:update).returns(true)
    ArtsdataMaintenanceService.stubs(:refresh_entity).returns("No authorized external identifier sameAs links found")

    patch deprecate_entity_statement_path, params: DEPRECATE_PARAMS

    assert_match(/Deprecated the claim/, flash[:notice])
    assert_match(/refreshing the entity failed.*No authorized external identifier/, flash[:alert])
  end

  test "deprecate_statement of a blank-node address sends its content" do
    @mock_update_client.expects(:update).with { |sparql| sparql.include?("?OBJECT_PLACEHOLDER <http://schema.org/postalCode> \"H2X 1Y2\" .") }.returns(true)
    ArtsdataMaintenanceService.stubs(:refresh_entity).returns(nil)

    patch deprecate_entity_statement_path, params: DEPRECATE_PARAMS.merge(
      base_predicate_ntriples: "<http://schema.org/address>",
      base_object_ntriples: "_:b0",
      base_object_content: ["<http://schema.org/postalCode> \"H2X 1Y2\""]
    )

    assert_match(/Deprecated the claim/, flash[:notice])
  end

  test "undeprecate_statement removes the rank and refreshes the entity" do
    @mock_update_client.expects(:update).with { |sparql| sparql.include?("DELETE") && sparql.include?("wikibase:DeprecatedRank") }.returns(true)
    ArtsdataMaintenanceService.expects(:refresh_entity).returns(nil)

    patch undeprecate_entity_statement_path, params: DEPRECATE_PARAMS.except(:reason_uri, :annotation_object_ntriples)

    assert_redirected_to entity_path(uri: "http://kg.artsdata.ca/resource/K5-1166")
    assert_equal "Undid the claim's deprecation.", flash[:notice]
  end

  test "undeprecate_statement redirects with an alert when the claim is invalid" do
    @mock_update_client.expects(:update).never

    patch undeprecate_entity_statement_path, params: DEPRECATE_PARAMS.merge(base_subject_ntriples: "_:b0")

    assert_equal "Could not undo the claim's deprecation.", flash[:alert]
  end

  test "deprecating is limited to the teams that can change a rank" do
    controller = ApplicationController.new
    {
      [{ "10808270" => "Artsdata Admins" }] => true,
      [{ "10808293" => "Artsdata Editors" }] => true,
      [{ "123" => "Another team" }] => false,
      [] => false
    }.each do |teams, allowed|
      controller.stubs(:session).returns({ teams: teams }.with_indifferent_access)
      assert_equal allowed, controller.send(:user_has_access?, "deprecate_statement"), "teams: #{teams}"
      assert_equal controller.send(:user_has_access?, "update_statement_rank"), controller.send(:user_has_access?, "deprecate_statement")
    end
  end

  test "deprecate and undo actions are gated by ensure_access" do
    before = EntityController._process_action_callbacks.select { |c| c.kind == :before && c.filter == :check_deprecate_statement_access }
    assert_equal 1, before.size
    controller = EntityController.new
    controller.expects(:ensure_access).with("deprecate_statement")
    controller.send(:check_deprecate_statement_access)
  end
end
