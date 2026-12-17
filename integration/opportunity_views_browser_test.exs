defmodule CrmWeb.OpportunityViewsBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 120_000
  alias EhosContract.SubscriptionRecord

  # Only the test listener can pause the projection between a reply and socket close.
  def init(opts), do: opts

  def call(%{method: "POST", path_info: ["projection", status]} = conn, _)
      when status in ["stale", "running"] do
    Crm.Repo.insert!(
      %SubscriptionRecord{
        name: "crm.opportunity_views:read_model:opportunity_views",
        kind: "read_model",
        mode: "inline",
        version: "1",
        status: status
      },
      on_conflict: [set: [status: status]],
      conflict_target: :name
    )

    Plug.Conn.send_resp(
      conn,
      200,
      Integer.to_string(Crm.Repo.aggregate("opportunity_views", :max, :revision) || 0)
    )
  end

  def call(conn, _), do: CrmWeb.Endpoint.call(conn, CrmWeb.Endpoint.init([]))

  for mode <- ~w(normal unavailable repeated direct) do
    test "lost save and revision replies with #{mode} rejoin", %{conn: conn} do
      exercise(conn, unquote(mode))
    end
  end

  defp exercise(conn, mode) do
    pid =
      start_supervised!({Bandit, plug: __MODULE__, port: 0, ip: :loopback, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    company = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)

    given("crm.create_opportunity", %{
      name: "Spring renewal",
      company_id: company,
      stage: :proposal
    })

    given("crm.create_opportunity", %{name: "Studio expansion", company_id: company, stage: :new})

    initial_events = Crm.Repo.aggregate(EhosContract.Event, :count)

    session = fn subject, grants ->
      get(signed_in(conn, subject, grants), "/opportunities").resp_cookies["_crm_key"].value
    end

    {output, code} =
      System.cmd("node", ["integration/opportunity_views_test.js", to_string(port)],
        env: [
          {"REJOIN", mode},
          {"AUTHOR_SESSION", session.("anna", member_capabilities())},
          {"READ_ONLY_SESSION", session.("anna", without(["crm.revise_opportunity_view"]))},
          {"VIEWER_SESSION", session.("ben", member_capabilities())},
          {"DENIED_SESSION", session.("ben", without(["crm.find_company"]))}
        ],
        stderr_to_stdout: true
      )

    assert code == 0, output
    assert Crm.Repo.aggregate("opportunity_views", :count) == 1
    assert Crm.Repo.aggregate("opportunity_views", :max, :revision) == 3
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == initial_events + 3
  end
end
