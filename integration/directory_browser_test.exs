defmodule CrmWeb.DirectoryBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a signed-in member edits a nested filter and uses all three layouts", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    for {name, person, title, owner} <- [
          {"Orchid Studio", "Ada Park", "Design lead", "Ada"},
          {"Harbor Works", "Mira Lake", "Director", "Mira"},
          {"Juniper Labs", "Sam Bell", "Engineer", "Mira"},
          {"Northlight", "Eli Snow", "Partnerships", nil},
          {"Cedar House", "Rowan Cole", "Product manager", "Ada"}
        ] do
      domain = String.downcase(String.replace(name, " ", "")) <> ".example"

      company =
        given(
          "crm.add_company",
          %{
            name: name,
            account_owner_id: owner,
            domain_name: %{primary_link_url: domain},
            annual_revenue: %{
              currency_code: "EUR",
              amount_micros: String.length(name) * 10_000_000_000
            }
          },
          :company_id
        )

      [first, last] = String.split(person)

      given("crm.add_person", %{
        company_id: company,
        job_title: title,
        name: %{first_name: first, last_name: last},
        emails: %{primary_email: String.downcase(first) <> "@" <> domain}
      })
    end

    cookie = get(signed_in(conn), "/companies").resp_cookies["_crm_key"].value

    {output, code} =
      System.cmd("node", ["integration/directory_test.js", to_string(port)],
        env: [{"FULL_SESSION", cookie}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end
