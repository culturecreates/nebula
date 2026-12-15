require "test_helper"

class ValidateControllerTest < ActionDispatch::IntegrationTest
  MINT_PREVIEW = /preview/

  test "show renders the card-validation frame with an error when the mint API times out" do
    stub_request(:get, MINT_PREVIEW).to_timeout

    get validate_url, params: { uri: "http://www.wikidata.org/entity/Q1", classToMint: "schema:Place" }

    assert_response :success
    assert_select "turbo-frame#card-validation .alert", text: /timed out/
  end

  test "show renders the frame with an error when the mint API returns a non-JSON body" do
    stub_request(:get, MINT_PREVIEW).to_return(status: 502, body: "<html>Bad Gateway</html>")

    get validate_url, params: { uri: "http://www.wikidata.org/entity/Q1", classToMint: "schema:Place" }

    assert_response :success
    assert_select "turbo-frame#card-validation .alert", text: /Error calling Mint Preview API/
  end

  test "show renders the frame with a data error when the mint API reports failure" do
    stub_request(:get, MINT_PREVIEW).to_return(status: 200, body: { status: "error", message: "bad data" }.to_json)

    get validate_url, params: { uri: "http://www.wikidata.org/entity/Q1", classToMint: "schema:Place" }

    assert_response :success
    assert_select "turbo-frame#card-validation .alert", text: /Data Error: bad data/
  end

  # As the mint API previews http://topo.art/r/t869: the VirtualLocation is a genid IRI that is
  # not in the knowledge graph yet, so its type and name must come from the preview data
  test "show displays the type and name of a VirtualLocation genid from the preview data" do
    genid = "http://kg.artsdata.ca/genid/fc8cccff864851f7"
    data = [
      {
        "@id" => "http://new.uri",
        "@type" => ["http://schema.org/Event"],
        "http://schema.org/name" => [{ "@value" => "4 heures", "@language" => "fr" }],
        "http://schema.org/location" => [{ "@id" => "http://kg.artsdata.ca/resource/K2-5987" }, { "@id" => genid }]
      },
      {
        "@id" => genid,
        "@type" => ["http://schema.org/VirtualLocation"],
        "http://schema.org/name" => [{ "@value" => "Virtuel", "@language" => "fr" }]
      }
    ]
    stub_request(:get, MINT_PREVIEW).to_return(status: 200, body: { status: "success", message: "Event looks good!", data: data }.to_json)

    get validate_url, params: { uri: "http://topo.art/r/t869", classToMint: "schema:Event" }

    assert_response :success
    assert_select "turbo-frame#card-validation .statement-object .meta" do
      assert_select ".statement", text: /Virtuel/
      assert_select ".statement", text: /VirtualLocation/
    end
    # the Artsdata place, which the preview does not describe, is still a card to dereference
    assert_select "turbo-frame[src*='card'][src*='K2-5987']"
    assert_select "turbo-frame[src*='card'][src*='fc8cccff864851f7']", count: 0
  end
end
