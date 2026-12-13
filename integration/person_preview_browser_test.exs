defmodule CrmWeb.PersonPreviewBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a signed-in member follows each contact and returns to the opener", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    company = given("crm.add_company", %{name: "North Studio"}, :company_id)

    for {first, last, job, deal} <- [
          {"Mira", "Lake", "Director", "Renewal"},
          {"Sam", "Bell", "Engineer", "Pilot"}
        ] do
      person =
        given(
          "crm.add_person",
          %{
            name: %{first_name: first, last_name: last},
            job_title: job,
            company_id: company,
            emails: %{primary_email: String.downcase(first) <> "@north.example"}
          },
          :person_id
        )

      if first == "Mira",
        do: given_as("member-alex", "crm.claim_person_ownership", %{person_id: person})

      given("crm.create_opportunity", %{
        name: deal,
        stage: :proposal,
        company_id: company,
        point_of_contact_id: person
      })
    end

    cookie = get(signed_in(conn), "/people").resp_cookies["_crm_key"].value

    limited =
      signed_in(
        conn,
        "reader",
        without(~w(crm.find_person_ownership crm.opportunities_of_person))
      )

    restricted = get(limited, "/people").resp_cookies["_crm_key"].value

    {output, status} =
      System.cmd("node", ["integration/person_preview_test.js", to_string(port)],
        env: [{"FULL_SESSION", cookie}, {"LIMITED_SESSION", restricted}],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end
end
