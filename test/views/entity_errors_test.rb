require "test_helper"

class EntityErrorsTest < ActionView::TestCase
  SUBJECT = RDF::URI("http://kg.artsdata.ca/resource/K23-7258")
  SH = RDF::Vocabulary.new("http://www.w3.org/ns/shacl#")

  def render_errors(solutions)
    SPARQL.stubs(:execute).returns(solutions)
    view.stubs(:display_label).returns("name")
    render partial: "application/entity_errors", locals: { subject: SUBJECT, graph: RDF::Graph.new }
  end

  test "a solution with nothing bound is skipped instead of raising" do
    render_errors(RDF::Query::Solutions.new([RDF::Query::Solution.new]))
    assert_select "p", count: 0
  end

  test "bound solutions still render, next to an empty one" do
    render_errors(RDF::Query::Solutions.new([
      RDF::Query::Solution.new,
      RDF::Query::Solution.new(resultMessage: RDF::Literal("Missing name"), resultSeverity: SH.Violation, resultPath: RDF::Vocab::SCHEMA.name),
      RDF::Query::Solution.new(resultMessage: RDF::Literal("Check date"), resultSeverity: SH.Warning)
    ]))
    assert_select "p", count: 2
    assert_select "p span[style='color:red;']", text: "Missing name"
    assert_select "p span[title='warning']", count: 1
  end

  test "the SHACL report is read from the given graph" do
    graph = RDF::Graph.new
    bn = RDF::Node.new
    graph << [bn, SH.focusNode, SUBJECT]
    graph << [bn, SH.resultMessage, RDF::Literal("Missing name")]
    graph << [bn, SH.resultSeverity, SH.Violation]
    view.stubs(:display_label).returns("name")
    render partial: "application/entity_errors", locals: { subject: SUBJECT, graph: graph }
    assert_select "p span[style='color:red;']", text: "Missing name"
  end
end
