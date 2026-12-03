# The controlled list of reasons a claim can be given the deprecated rank
# (wikibase:DeprecatedRank), written as `wdt:P2241 <reason>` ("reason for deprecated rank")
# on the claim's quoted triple. See Entity#deprecate_statement.
#
# Reuse a Wikidata "reason for deprecated rank" item where one fits, so the data reads the
# same as Wikidata's. To add a reason, add an entry here plus its label under
# entity.deprecate.reasons in config/locales/*.yml.
class DeprecationReason
  REASONS = {
    "http://www.wikidata.org/entity/Q41755623" => :wrong_value # Wikidata: "incorrect value"
  }.freeze

  def self.uris
    REASONS.keys
  end

  def self.valid?(uri)
    REASONS.key?(uri.to_s)
  end

  # The label in +locale+ (the UI's by default), or the URI itself for a reason no longer in the
  # list (it can still be on old data), so the badge never breaks.
  def self.label(uri, locale: I18n.locale)
    key = REASONS[uri.to_s]
    key ? I18n.t("entity.deprecate.reasons.#{key}", locale: locale) : uri.to_s
  end

  # [[label, uri], ...] for options_for_select
  def self.options
    uris.map { |uri| [label(uri), uri] }
  end
end
