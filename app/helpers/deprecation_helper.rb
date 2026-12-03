# Views for a claim's deprecated rank (see Entity#deprecate_statement): the badge, the
# "Deprecate…" item that opens entity/_deprecate_claim_modal, and the "Undo deprecation" form.
module DeprecationHelper
  WIKIBASE_RANK = RDF::URI("http://wikiba.se/ontology#rank")
  DEPRECATED_RANK = RDF::URI("http://wikiba.se/ontology#DeprecatedRank")
  REASON_FOR_DEPRECATED_RANK = RDF::URI("http://www.wikidata.org/prop/direct/P2241")
  SOURCE_PREDICATES = [RDF::Vocab::PROV.hadPrimarySource, RDF::Vocab::PROV.wasDerivedFrom].freeze

  # nil if the claim the +annotations+ are about isn't deprecated, otherwise
  # { reasons: [label, ...], notes: [RDF::Literal, ...] }.
  def claim_deprecation(annotations)
    return nil unless annotations.any? { |a| a.predicate == WIKIBASE_RANK && a.object == DEPRECATED_RANK }

    {
      reasons: annotations.select { |a| a.predicate == REASON_FOR_DEPRECATED_RANK }.map { |a| DeprecationReason.label(a.object) },
      notes: annotations.select { |a| a.predicate == RDF::RDFS.comment }.map(&:object)
    }
  end

  # The rank, reason and note of a deprecated claim are shown as its badge, not as annotations.
  def deprecation_annotation?(annotation, deprecation)
    deprecation.present? && [WIKIBASE_RANK, REASON_FOR_DEPRECATED_RANK, RDF::RDFS.comment].include?(annotation.predicate)
  end

  # Whether this user gets the Deprecate… / Undo deprecation UI: the feature flag is on and they
  # can change a rank. EntityController checks the same with ensure_access("deprecate_statement").
  def deprecate_claims_enabled?
    Rails.application.config.feature_deprecate_statement_enabled && user_has_access?("deprecate_statement")
  end

  def source_annotation?(annotation)
    SOURCE_PREDICATES.include?(annotation.predicate)
  end

  # The fields that identify +claim+ (an RDF::Statement, the subject of its annotations), as
  # EntityController#claim_params reads them, or nil when the claim can't be deprecated here:
  # only core-graph claims, when the feature is on, by users who can change a rank, in the forward direction, and with a
  # blank-node subject only when it's reached from an IRI.
  def deprecatable_claim_fields(claim, graph:, graph_name_uri:, triple_inverted: false, root_subject_ntriples: nil, path_predicates: nil)
    return nil unless claim.is_a?(RDF::Statement) && graph_name_uri == Entity::CORE_GRAPH_URI
    return nil if ActiveModel::Type::Boolean.new.cast(triple_inverted)
    return nil unless deprecate_claims_enabled?

    fields = {
      entity_uri: params[:uri] || params[:subject],
      graph_name_uri: graph_name_uri,
      base_subject_ntriples: claim.subject.to_ntriples,
      base_predicate_ntriples: claim.predicate.to_ntriples,
      base_object_ntriples: claim.object.to_ntriples
    }
    if claim.subject.node?
      return nil unless root_subject_ntriples.to_s.match?(/\A<[^<]/) && path_predicates.present?
      fields[:root_subject_ntriples] = root_subject_ntriples
      fields[:path_predicates] = path_predicates
    end
    if claim.object.node?
      fields[:base_object_content] = graph.query([claim.object, nil, nil])
        .reject { |s| s.object.node? }
        .map { |s| "#{s.predicate.to_ntriples} #{s.object.to_ntriples}" }
    end
    fields
  end

  # Hidden fields for a claim's fields, arrays as name[] fields.
  def claim_hidden_fields(fields)
    safe_join(fields.flat_map do |name, value|
      if value.is_a?(Array)
        value.map { |v| hidden_field_tag("#{name}[]", v, id: nil) }
      else
        [hidden_field_tag(name, value, id: nil)]
      end
    end)
  end

  # data-* attributes for a "Deprecate…" item: Bootstrap opens the shared modal, and the
  # deprecate-claim controller copies the rest into its form and its read-only summary.
  def deprecate_claim_data(fields, claim:, source:, graph:)
    {
      bs_toggle: "modal",
      bs_target: "#deprecateClaimModal",
      claim_property: use_prefix(claim.predicate),
      claim_value: claim_text(claim.object, graph),
      claim_source: use_prefix(source),
      annotation_object_ntriples: source.to_ntriples
    }.merge(fields) # arrays (path_predicates, base_object_content) are rendered as JSON
  end

  # A term as plain text for the modal's read-only summary of the claim.
  def claim_text(term, graph)
    if term.node?
      graph.query([term, nil, nil]).reject { |s| s.object.node? }
        .map { |s| "#{use_prefix(s.predicate)}: #{claim_text(s.object, graph)}" }.join("; ")
    elsif term.literal?
      term.language? ? "#{term.value} @#{term.language}" : term.value
    else
      use_prefix(term)
    end
  end
end
