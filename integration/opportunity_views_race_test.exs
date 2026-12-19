defmodule Crm.OpportunityViewsRaceTest do
  # Run alone on a fresh MIX_TEST_PARTITION=gro279race<suffix>. The rebuild commits.
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox

  test "a rebuild after the API availability check cannot turn saved views into an empty page" do
    assert "crm_testgro279race" <> suffix = Repo.config()[:database]
    assert suffix != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    EhosContract.Subscription.register!(Repo)
    token = member("anna")
    company = create(token, "crm.add_company", %{}, "company_id")
    definition = Crm.OpportunityViews.Definition.encode(["proposal"], company)

    id =
      create(token, "crm.save_opportunity_view", %{definition: definition}, "opportunity_view_id")

    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        [:phoenix, :router_dispatch, :start],
        &__MODULE__.rebuild/4,
        {self(), ref}
      )

    on_exit(fn -> :telemetry.detach(ref) end)
    page = %{page: 1, page_size: 10}
    result = query(token, "crm.list_opportunity_views", page)
    assert_received {^ref, :ok}
    assert [%{"opportunity_view_id" => ^id}] = rows(result)
    assert query(token, "crm.list_opportunity_views", page).status == 503
  end

  @spec rebuild(list(), map(), map(), {pid(), reference()}) :: :ok
  def rebuild(_, _, _, {pid, ref}) when pid == self() do
    :telemetry.detach(ref)

    result =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          EhosContract.Subscription.rebuild(Repo, "crm.companies:read_model:companies")
        end)
      end)
      |> Task.await()

    send(pid, {ref, result})
    :ok
  end

  def rebuild(_, _, _, _), do: :ok
end
