require "test_helper"

class AnnotationsDeprecationTest < ActionView::TestCase
  include DeprecationHelper

  ENTITY = RDF::URI("http://kg.artsdata.ca/resource/K5-1166")
  SOURCE = RDF::URI("http://kg.artsdata.ca/resource/source1")
  CORE = "http://kg.artsdata.ca/core"
  SCHEMA = RDF::Vocab::SCHEMA

  # A French controller test can leave I18n.locale set (ApplicationController#set_locale assigns it).
  teardown do
    I18n.locale = @previous_locale
    Rails.application.config.feature_deprecate_statement_enabled = @previous_flag
  end

  def setup
    @previous_locale = I18n.locale
    I18n.locale = :en
    @previous_flag = Rails.application.config.feature_deprecate_statement_enabled
    Rails.application.config.feature_deprecate_statement_enabled = true
    @graph = RDF::Graph.new
    @claim = RDF::Statement(ENTITY, SCHEMA.hasOccupation, RDF::Literal("Humouriste"))
    @graph << [@claim, RDF::Vocab::PROV.wasDerivedFrom, SOURCE]
    @access = true
    access = -> { @access }
    view.define_singleton_method(:user_has_access?) { |feature| feature == "deprecate_statement" && access.call }
    view.define_singleton_method(:auto_dereference) { |*_args| false }
    controller.params[:uri] = ENTITY.to_s
  end

  def deprecate!(note: nil)
    @graph << [@claim, DeprecationHelper::WIKIBASE_RANK, DeprecationHelper::DEPRECATED_RANK]
    @graph << [@claim, DeprecationHelper::REASON_FOR_DEPRECATED_RANK, RDF::URI("http://www.wikidata.org/entity/Q41755623")]
    @graph << [@claim, RDF::RDFS.comment, RDF::Literal.new(note, language: "en")] if note
  end

  def render_annotations(graph_name_uri: CORE, **locals)
    render partial: "application/annotations", locals: {
      annotations: @graph.query([@claim, nil, nil]), graph: @graph, graph_name_uri: graph_name_uri
    }.merge(locals)
  end

  test "a source's menu offers Deprecate…, which opens the shared modal with the claim" do
    render_annotations

    assert_select "button.dropdown-item[data-bs-toggle='modal'][data-bs-target='#deprecateClaimModal']", text: "Deprecate…" do |buttons|
      button = buttons.first
      assert_equal ENTITY.to_s, button["data-entity-uri"]
      assert_equal CORE, button["data-graph-name-uri"]
      assert_equal ENTITY.to_ntriples, button["data-base-subject-ntriples"]
      assert_equal "<http://schema.org/hasOccupation>", button["data-base-predicate-ntriples"]
      assert_equal '"Humouriste"', button["data-base-object-ntriples"]
      assert_equal SOURCE.to_ntriples, button["data-annotation-object-ntriples"]
      assert_equal "schema:hasOccupation", button["data-claim-property"]
      assert_equal "Humouriste", button["data-claim-value"]
    end
    assert_select ".claim-deprecation", count: 0
  end

  test "Deprecate… is offered only on the core graph, to users who can change a rank, in the forward direction" do
    render_annotations(graph_name_uri: "http://kg.artsdata.ca/graph/other")
    assert_select "[data-bs-target='#deprecateClaimModal']", count: 0

    render_annotations(triple_inverted: true)
    assert_select "[data-bs-target='#deprecateClaimModal']", count: 0

    @access = false
    render_annotations
    assert_select "[data-bs-target='#deprecateClaimModal']", count: 0
  end

  test "with the feature flag off, nothing offers to deprecate or undo, but the badge still shows" do
    Rails.application.config.feature_deprecate_statement_enabled = false
    render_annotations
    assert_select "[data-bs-target='#deprecateClaimModal']", count: 0
    refute deprecate_claims_enabled?

    deprecate!
    render_annotations
    assert_select ".claim-deprecation .badge", text: /Deprecated: Wrong value/
    assert_select "form[action='/entity/statement/undeprecate']", count: 0
  end

  test "the feature flag ships off" do
    assert_equal false, @previous_flag # its value from config/initializers/feature_flags.rb
  end

  test "a deprecated claim shows a badge with its reason and note, and its menus offer Undo deprecation" do
    deprecate!(note: "Not a comedian")
    render_annotations

    assert_select ".claim-deprecation .badge[title='Not a comedian']", text: /Deprecated: Wrong value/
    # the badge's menu, and the source's menu (which also sends the source)
    assert_select "form[action='/entity/statement/undeprecate'] button", text: "Undo deprecation", count: 2
    assert_select "form[action='/entity/statement/undeprecate'] input[name='annotation_object_ntriples'][value='#{SOURCE.to_ntriples}']", count: 1
    assert_select "[data-bs-target='#deprecateClaimModal']", count: 0
    # the rank, reason and note aren't listed as annotations
    assert_select ".accordion-button span", text: /1\s+annotation\b/
  end

  test "a blank-node value sends its content to identify it" do
    address = RDF::Node.new
    @claim = RDF::Statement(ENTITY, SCHEMA.address, address)
    @graph << [@claim, RDF::Vocab::PROV.wasDerivedFrom, SOURCE]
    @graph << [address, SCHEMA.postalCode, RDF::Literal("H2X 1Y2")]
    render_annotations

    assert_select "[data-bs-target='#deprecateClaimModal']" do |buttons|
      assert_equal ['<http://schema.org/postalCode> "H2X 1Y2"'], JSON.parse(buttons.first["data-base-object-content"])
      assert_equal "schema:postalCode: H2X 1Y2", buttons.first["data-claim-value"]
    end
  end

  test "the modal's reason has no selectable blank option and Deprecate starts disabled" do
    render partial: "entity/deprecate_claim_modal"

    assert_select "#deprecateClaimModal[data-controller='deprecate-claim']"
    assert_select "select[name='reason_uri'][required] option[value='']:not([disabled])", count: 0
    assert_select "select[name='reason_uri'] option[value='http://www.wikidata.org/entity/Q41755623']", text: "Wrong value"
    assert_select "select[name='note_language'] option[selected][value='en']"
    assert_select "button[type='submit'][disabled]", text: "Deprecate"
    %w[entityUri graphNameUri baseSubjectNtriples basePredicateNtriples baseObjectNtriples annotationObjectNtriples rootSubjectNtriples].each do |field|
      assert_select "input[type='hidden'][data-claim-field='#{field}']", count: 1
    end
  end
end
