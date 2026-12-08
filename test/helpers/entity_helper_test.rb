require 'test_helper'
include EntityHelper

class EntityHelperTest < ActionView::TestCase

  test "authorized_external_identifier_sources returns the external URIs asserting sameAs the entity" do
    entity_uri = "http://kg.artsdata.ca/resource/K1"
    external_uri = "http://www.wikidata.org/entity/Q1"

    Entity.any_instance.stubs(:load_authorized_external_identifiers)
    Entity.any_instance.stubs(:graph).returns(
      RDF::Graph.new << RDF::Statement(RDF::URI(entity_uri), RDF::URI("http://schema.org/sameAs"), RDF::URI(external_uri))
    )

    entity = Entity.new(entity_uri: entity_uri)
    sources = authorized_external_identifier_sources(entity)

    assert_equal [RDF::URI(external_uri)], sources
  end

  test "authorized_external_identifier_sources returns an empty array when there are no external identifiers" do
    entity_uri = "http://kg.artsdata.ca/resource/K2"

    Entity.any_instance.stubs(:load_authorized_external_identifiers)
    Entity.any_instance.stubs(:graph).returns(RDF::Graph.new)

    entity = Entity.new(entity_uri: entity_uri)
    assert_equal [], authorized_external_identifier_sources(entity)
  end

  test "display_label shows a SHACL message only on the focus node it was reported for" do
    sh = RDF::Vocabulary.new("http://www.w3.org/ns/shacl#")
    schema_name = RDF::URI("http://schema.org/name")
    place = RDF::URI("https://example.com/place")
    annotation = RDF::Node.new
    result = RDF::Node.new
    graph = RDF::Graph.new
    graph << [schema_name, RDF::RDFS.label, "name"]
    graph << [place, schema_name, "Place"]
    graph << [annotation, schema_name, "Annotation"]
    graph << [result, sh.focusNode, place]
    graph << [result, sh.resultPath, schema_name]
    graph << [result, sh.resultMessage, "Name has a problem"]
    @entity = Entity.new(entity_uri: place.to_s, graph: graph)

    assert_includes display_label(schema_name, focus_node: place), "Name has a problem"
    assert_includes display_label(schema_name), "Name has a problem"
    refute_includes display_label(schema_name, focus_node: annotation), "Name has a problem"
  end

  test "display_literal shows line feeds in plain text as line breaks" do
    literal = RDF::Literal.new("GRANDE\n\nMélissa revient sur scène\r\n", language: :fr)

    html = display_literal(literal)

    assert_includes html, "GRANDE<br><br>Mélissa revient sur scène<span"
  end

  test "display_literal leaves line feeds alone in values that contain HTML" do
    literal = RDF::Literal.new("<p>First</p>\n<p>Second</p>")

    html = display_literal(literal)

    assert_includes html, "<p>First</p>\n<p>Second</p>"
    refute_includes html, "<br>"
  end

  test "display_literal puts the HTML source switch in a controls panel under the value when it contains HTML" do
    literal = RDF::Literal.new("<p>Bonjour</p>", language: :fr)

    html = display_literal(literal)

    assert_includes html, "<div class='nebula-literal' data-controller='html-toggle'>"
    assert_match(/<div class='nebula-literal-controls'><label class='form-check form-switch nebula-html-toggle'[^>]*><input [^>]*role='switch'.*?><i class='fa-brands fa-html5'><\/i><\/label><\/div>/, html)
    assert_includes html, "<span data-html-toggle-target='rendered'><p>Bonjour</p></span>"
    assert_includes html, "<span class='nebula-html-source' data-html-toggle-target='source' hidden>&lt;p&gt;Bonjour&lt;/p&gt;</span>"
    assert_includes html, "&nbsp;fr</span></span><div class='nebula-literal-controls'>"
    refute_includes html, "read-more"
  end

  test "display_literal puts the HTML source switch and Read more in the controls panel for long HTML values" do
    literal = RDF::Literal.new("<p>#{(["mot"] * 40).join(" ")}</p>", language: :fr)

    html = display_literal(literal)

    assert_includes html, "data-controller='read-more html-toggle'"
    assert_match(/<div class='nebula-literal-controls'><label .*?<\/label><button [^>]*data-action='read-more#toggle'>Read more ↓<\/button><\/div>/, html)
    assert_includes html, "<span class='nebula-field' data-read-more-target='content'>"
  end

  test "display_literal puts only Read more in the controls panel for long plain text" do
    literal = RDF::Literal.new((["mot"] * 40).join(" "), language: :fr)

    html = display_literal(literal)

    assert_includes html, "<div class='nebula-literal' data-controller='read-more'"
    assert_match(/<div class='nebula-literal-controls'><button [^>]*data-action='read-more#toggle'>/, html)
    refute_includes html, "html-toggle"
  end

  test "display_literal shows no controls panel for short plain text" do
    literal = RDF::Literal.new("Bonjour", language: :fr)

    html = display_literal(literal)

    refute_includes html, "nebula-literal-controls"
    refute_includes html, "fa-html5"
    refute_includes html, "html-toggle"
  end
end
