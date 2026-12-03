require 'test_helper'

# Runs the SPARQL that Entity#deprecate_statement / #undeprecate_statement generate against an
# in-memory repository, to check what they write to the core and logs graphs.
class DeprecateStatementSparqlTest < ActiveSupport::TestCase
  CORE = RDF::URI("http://kg.artsdata.ca/core")
  LOGS = RDF::URI("http://kg.artsdata.ca/logs")
  ENTITY = RDF::URI("http://kg.artsdata.ca/resource/K5-1166")
  SOURCE = RDF::URI("http://kg.artsdata.ca/resource/source1")
  OTHER_SOURCE = RDF::URI("http://kg.artsdata.ca/resource/source2")
  WRONG_VALUE = "http://www.wikidata.org/entity/Q41755623"
  AGENT = "https://github.com/someone#this"

  RANK = RDF::URI("http://wikiba.se/ontology#rank")
  DEPRECATED_RANK = RDF::URI("http://wikiba.se/ontology#DeprecatedRank")
  REASON = RDF::URI("http://www.wikidata.org/prop/direct/P2241")
  PROV = RDF::Vocab::PROV
  SCHEMA = RDF::Vocab::SCHEMA

  # Stands in for the GraphDB update client: runs each update against @repository.
  class RepositoryClient
    attr_reader :updates

    def initialize(repository)
      @repository = repository
      @updates = []
    end

    def update(sparql)
      @updates << sparql
      SPARQL::Grammar.parse(sparql, update: true).execute(@repository)
      true
    end
  end

  def setup
    @repository = RDF::Repository.new
    @client = RepositoryClient.new(@repository)
    @entity = Entity.new(entity_uri: ENTITY.to_s)
    @entity.stubs(:artsdata_update_client).returns(@client)

    @occupation = RDF::Statement(ENTITY, SCHEMA.hasOccupation, RDF::Literal("Humouriste"))
    insert(@occupation, PROV.wasDerivedFrom, SOURCE)
  end

  def insert(subject, predicate, object)
    @repository.insert(RDF::Statement(subject, predicate, object, graph_name: CORE))
  end

  def core?(subject, predicate, object)
    @repository.has_statement?(RDF::Statement(subject, predicate, object, graph_name: CORE))
  end

  def deprecate(**options)
    @entity.deprecate_statement(**{
      base_subject: ENTITY.to_ntriples,
      base_predicate: SCHEMA.hasOccupation.to_ntriples,
      base_object: '"Humouriste"',
      source: SOURCE.to_ntriples,
      reason: WRONG_VALUE,
      agent: AGENT
    }.merge(options))
  end

  def undeprecate(**options)
    @entity.undeprecate_statement(**{
      base_subject: ENTITY.to_ntriples,
      base_predicate: SCHEMA.hasOccupation.to_ntriples,
      base_object: '"Humouriste"',
      agent: AGENT
    }.merge(options))
  end

  def comments(subject)
    @repository.query({ subject: subject, predicate: RDF::RDFS.comment, graph_name: CORE }).map(&:object)
  end

  def activities
    @repository.query({ subject: RDF::URI("#{ENTITY}_dataset"), predicate: PROV.wasInfluencedBy, graph_name: LOGS }).map(&:object)
  end

  test "deprecates a claim with a reason and no note" do
    assert deprecate

    assert core?(@occupation, RANK, DEPRECATED_RANK)
    assert core?(@occupation, REASON, RDF::URI(WRONG_VALUE))
    assert_empty comments(@occupation)
    assert core?(@occupation, PROV.wasDerivedFrom, SOURCE), "the source annotation stays"
  end

  test "writes the note with its language only when there is one" do
    assert deprecate(note: "  Pas humoriste, c'est \"sa sœur\" \\ voir le site  ", note_language: "fr")

    assert_equal [RDF::Literal.new("Pas humoriste, c'est \"sa sœur\" \\ voir le site", language: "fr")], comments(@occupation)
  end

  test "a note containing a placeholder name is written as typed" do
    assert deprecate(note: "# ACTIVITY_COMMENT_INSERT_PLACEHOLDER <SOURCE_PLACEHOLDER>")

    assert_equal ["# ACTIVITY_COMMENT_INSERT_PLACEHOLDER <SOURCE_PLACEHOLDER>"], comments(@occupation).map(&:value)
  end

  test "logs who and when as a prov:Activity without annotating the claim in the logs graph" do
    assert deprecate(note: "see site")

    assert_equal 1, activities.size
    activity = activities.first
    assert_match %r{\A#{ENTITY}_deprecate_}, activity.to_s
    assert @repository.has_statement?(RDF::Statement(activity, RDF.type, PROV.Activity, graph_name: LOGS))
    assert @repository.has_statement?(RDF::Statement(activity, PROV.wasAssociatedWith, RDF::URI(AGENT), graph_name: LOGS))
    started = @repository.query({ subject: activity, predicate: PROV.startedAtTime, graph_name: LOGS }).first
    assert_equal RDF::XSD.dateTime, started.object.datatype
    comment = @repository.query({ subject: activity, predicate: RDF::RDFS.comment, graph_name: LOGS }).first.object.value
    assert_includes comment, "Wrong value"
    assert_includes comment, "see site"

    # load_rdfstar_graph.sparql hides any claim annotated in the logs graph
    assert_empty @repository.query({ subject: @occupation, graph_name: LOGS }).to_a
  end

  test "rejects a missing or unknown reason without writing" do
    refute deprecate(reason: nil)
    refute deprecate(reason: "")
    refute deprecate(reason: "http://www.wikidata.org/entity/Q1")
    assert_empty @client.updates
  end

  test "rejects a missing source, an invalid note language or a non-Artsdata entity" do
    refute deprecate(source: nil)
    refute deprecate(note: "x", note_language: "en\" . } DROP ALL {")
    @entity = Entity.new(entity_uri: "https://example.org/thing")
    @entity.stubs(:artsdata_update_client).returns(@client)
    refute deprecate
    assert_empty @client.updates
  end

  test "writes nothing when the claim isn't from that source" do
    assert deprecate(source: OTHER_SOURCE.to_ntriples)

    refute core?(@occupation, RANK, DEPRECATED_RANK)
    assert_empty activities
  end

  test "only the parsed term reaches the query" do
    assert deprecate(base_object: '"Humouriste" . } } ; DROP ALL ; INSERT DATA { GRAPH <x> { <a> <b> <c> } } #')

    assert core?(@occupation, RANK, DEPRECATED_RANK)
    assert_equal 1, @client.updates.size
    refute_includes @client.updates.first, "DROP ALL"
  end

  test "deprecating again replaces the reason and note" do
    old_reason = RDF::URI("http://www.wikidata.org/entity/Q00")
    insert(@occupation, RANK, DEPRECATED_RANK)
    insert(@occupation, REASON, old_reason)
    insert(@occupation, RDF::RDFS.comment, RDF::Literal.new("old", language: "en"))

    assert deprecate(note: "new")

    refute core?(@occupation, REASON, old_reason)
    assert core?(@occupation, REASON, RDF::URI(WRONG_VALUE))
    assert_equal ["new"], comments(@occupation).map(&:value)
  end

  test "undo removes the rank, reason and note and logs it" do
    assert deprecate(note: "see site")
    assert undeprecate

    refute core?(@occupation, RANK, DEPRECATED_RANK)
    refute core?(@occupation, REASON, RDF::URI(WRONG_VALUE))
    assert_empty comments(@occupation)
    assert core?(@occupation, PROV.wasDerivedFrom, SOURCE)
    assert_equal 2, activities.size
    assert activities.any? { |a| a.to_s.include?("_undeprecate_") }
  end

  test "undo works through a source, and does nothing when the claim isn't deprecated" do
    assert deprecate
    assert undeprecate(source: SOURCE.to_ntriples)
    refute core?(@occupation, RANK, DEPRECATED_RANK)

    activity_count = activities.size
    assert undeprecate
    assert_equal activity_count, activities.size, "no activity is logged for a claim that wasn't deprecated"
  end
end

# A blank-node value can't be referenced by its label, so it's bound by the link, the source and
# its content. One source can claim several addresses.
class DeprecateBlankNodeStatementSparqlTest < ActiveSupport::TestCase
  CORE = RDF::URI("http://kg.artsdata.ca/core")
  ENTITY = RDF::URI("http://kg.artsdata.ca/resource/K23-300")
  SOURCE = RDF::URI("http://kg.artsdata.ca/resource/source1")
  WRONG_VALUE = "http://www.wikidata.org/entity/Q41755623"
  RANK = RDF::URI("http://wikiba.se/ontology#rank")
  DEPRECATED_RANK = RDF::URI("http://wikiba.se/ontology#DeprecatedRank")
  SCHEMA = RDF::Vocab::SCHEMA

  def setup
    @repository = RDF::Repository.new
    @entity = Entity.new(entity_uri: ENTITY.to_s)
    @entity.stubs(:artsdata_update_client).returns(DeprecateStatementSparqlTest::RepositoryClient.new(@repository))

    @address = add_address("123 Main St", "H2X 1Y2")
    @other_address = add_address("9 Other Rd", "H3Z 2Y7")
  end

  def add_address(street, postal_code)
    node = RDF::Node.new
    [
      [ENTITY, SCHEMA.address, node],
      [node, SCHEMA.streetAddress, RDF::Literal(street)],
      [node, SCHEMA.postalCode, RDF::Literal(postal_code)],
      [RDF::Statement(ENTITY, SCHEMA.address, node), RDF::Vocab::PROV.wasDerivedFrom, SOURCE]
    ].each { |s, p, o| @repository.insert(RDF::Statement(s, p, o, graph_name: CORE)) }
    node
  end

  def deprecated?(node)
    @repository.has_statement?(RDF::Statement(RDF::Statement(ENTITY, SCHEMA.address, node), RANK, DEPRECATED_RANK, graph_name: CORE))
  end

  def address_claim(**options)
    {
      base_subject: ENTITY.to_ntriples,
      base_predicate: SCHEMA.address.to_ntriples,
      base_object: "_:b0", # the label the page saw, meaningless to GraphDB
      base_object_content: [
        "#{SCHEMA.streetAddress.to_ntriples} \"123 Main St\"",
        "#{SCHEMA.postalCode.to_ntriples} \"H2X 1Y2\""
      ]
    }.merge(options)
  end

  test "deprecates only the address with that content" do
    assert @entity.deprecate_statement(**address_claim, source: SOURCE.to_ntriples, reason: WRONG_VALUE)

    assert deprecated?(@address)
    refute deprecated?(@other_address)
  end

  test "undo removes the rank from only that address" do
    @entity.deprecate_statement(**address_claim, source: SOURCE.to_ntriples, reason: WRONG_VALUE)
    @entity.deprecate_statement(**address_claim(base_object_content: [
      "#{SCHEMA.streetAddress.to_ntriples} \"9 Other Rd\"", "#{SCHEMA.postalCode.to_ntriples} \"H3Z 2Y7\""
    ]), source: SOURCE.to_ntriples, reason: WRONG_VALUE)
    assert deprecated?(@other_address)

    assert @entity.undeprecate_statement(**address_claim)

    refute deprecated?(@address)
    assert deprecated?(@other_address)
  end

  test "a blank-node subject is reached from its root" do
    postal_code = RDF::Statement(@address, SCHEMA.postalCode, RDF::Literal("H2X 1Y2"))
    @repository.insert(RDF::Statement(postal_code, RDF::Vocab::PROV.wasDerivedFrom, SOURCE, graph_name: CORE))

    assert @entity.deprecate_statement(
      base_subject: "_:b0", base_predicate: SCHEMA.postalCode.to_ntriples, base_object: '"H2X 1Y2"',
      root_subject: ENTITY.to_ntriples, path_predicates: [SCHEMA.address.to_ntriples],
      source: SOURCE.to_ntriples, reason: WRONG_VALUE
    )

    assert @repository.has_statement?(RDF::Statement(postal_code, RANK, DEPRECATED_RANK, graph_name: CORE))
  end

  test "a blank-node subject without a path is rejected" do
    refute @entity.deprecate_statement(
      base_subject: "_:b0", base_predicate: SCHEMA.postalCode.to_ntriples, base_object: '"H2X 1Y2"',
      source: SOURCE.to_ntriples, reason: WRONG_VALUE
    )
  end
end
