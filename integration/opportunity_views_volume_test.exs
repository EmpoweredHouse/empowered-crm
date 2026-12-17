defmodule CrmWeb.OpportunityViewsVolumeTest do
  use CrmWeb.ApiCase
  @moduletag timeout: 120_000

  test "resolution includes every active match beyond a thousand opportunities" do
    token = member("anna")

    id =
      create(
        token,
        "crm.save_opportunity_view",
        %{definition: ~s|{"stages":["proposal"]}|},
        "opportunity_view_id"
      )

    expected =
      for _ <- 1..1001,
          do: create(token, "crm.create_opportunity", %{stage: "proposal"}, "opportunity_id")

    snapshot = row(query(token, "crm.resolve_opportunity_view", %{opportunity_view_id: id}))
    assert snapshot["opportunity_ids"] == Enum.sort(expected)
  end
end
