# Calls to the Artsdata Maintenance API (artsdata-api) made from server-side actions.
# The interactive refresh with its dry-run preview is MaintenanceController#refresh_entity.
class ArtsdataMaintenanceService
  # Apply a refresh of +uri+ from its sources, so artsdata-api recalculates the asserted values,
  # e.g. after a claim's rank changed. Returns nil on success, or an error message.
  def self.refresh_entity(uri, publisher:, timeout: 15)
    response = HTTParty.post(
      Rails.application.config.artsdata_maintenance_endpoint + "/refresh_entity",
      body: { uri: uri, publisher: publisher, dryrun: false }.to_json,
      headers: { "Content-Type" => "application/json" },
      timeout: timeout
    )
    return nil if response.code == 200

    message = response.parsed_response.is_a?(Hash) ? response.parsed_response["message"] : nil
    message.presence || "Artsdata Maintenance API returned #{response.code}: #{response.body.to_s.truncate(300)}"
  rescue Net::OpenTimeout, Net::ReadTimeout
    "Artsdata Maintenance API did not respond within #{timeout} seconds"
  rescue StandardError => e
    "Error connecting to Artsdata Maintenance API: #{e.message}"
  end
end
