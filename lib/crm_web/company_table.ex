defmodule CrmWeb.CompanyTable do
  @moduledoc "One server-side read of a company table, its authorized cells, groups and footer."
  alias Crm.Bookings.Abv
  alias Crm.Companies.Totals

  alias CrmWeb.{
    ContractCall,
    Directory,
    DirectoryControls,
    RecordValues,
    SavedDirectory,
    WorkspaceDirectory
  }

  @spec load(map(), struct(), list(), atom()) :: {:ok, map(), map(), map() | nil} | :invalid
  def load(a, %{kind: :company, layout: "table"} = c, custom, dimension) do
    Crm.ReadModels.consistent(fn ->
      with true <- SavedDirectory.current?(a),
           true <- WorkspaceDirectory.current?(a, c),
           {:ok, ^custom} <- WorkspaceDirectory.columns(a, c),
           opts = Directory.options(:company, a.actor),
           {:ok, params} <- DirectoryControls.query(c, opts) do
        selection = Map.take(params, [:q, :filter, :in_trash]) |> Map.put(:group_by, dimension)
        read(a, c, custom, selection, opts[:tree_version])
      else
        _ -> :invalid
      end
    end)
  end

  defp read(a, c, custom, p, tree) do
    abv =
      not c.trash and Enum.any?(custom, &Map.get(&1, :abv, false)) and
        Crm.Bookings.allowed?(a.actor, "crm.find_company_abv")

    fields = if abv, do: custom, else: Enum.reject(custom, &Map.get(&1, :abv, false))
    previous = c.traversal || %{summary: a.summary_cut, booking: a.booking_cut}
    a = %{a | summary_cut: previous.summary, booking_cut: previous.booking}
    reader = fn changed -> table(a, c, fields, p, tree, abv, changed) end

    {result, cut} =
      if abv, do: Abv.page(a.actor, a.booking_cut, reader), else: {reader.(false), nil}

    with {:ok, page, cells} <- result, do: {:ok, page, cells, cut}
  end

  defp table(a, c, fields, p, tree, abv, changed) do
    bound = abv and Abv.bound?(a.actor, fields)
    {totals, membership} = Totals.capture(c, fn -> summaries(a.actor, c, p, bound) end)

    version =
      {membership, tree, a.saved.revision, c.workspace, fields, totals, a.actor}

    cut = :crypto.hash(:sha256, :erlang.term_to_binary(version))
    restart = a.paused or changed or (a.summary_cut != nil and a.summary_cut != cut)
    controls = if restart, do: %{c | page: 1}, else: c

    with {:ok, page} <- Directory.load(a.session, a.actor, controls) do
      cells = RecordValues.cells(a, fields, page.rows)
      {:ok, Map.merge(page, Map.put(totals, :summary_cut, cut)), cells}
    end
  end

  defp summaries(actor, c, p, abv) do
    visible =
      (is_nil(p.group_by) or to_string(p.group_by) in c.columns) and
        Enum.all?(DirectoryControls.nodes(c.filter), &visible?(&1, c.columns))

    directory =
      if visible and "revenue" in c.columns and Totals.allowed?(actor),
        do: ContractCall.rows(actor, "crm.company_directory_totals", p),
        else: []

    bookings =
      if visible and abv and Crm.Bookings.allowed?(actor, "crm.company_abv_totals"),
        do: ContractCall.rows(actor, "crm.company_abv_totals", p),
        else: []

    %{directory_totals: directory, abv_totals: bookings}
  end

  defp visible?(%{field: field}, columns) do
    column = %{
      "domain_name" => "domain",
      "annual_revenue" => "revenue",
      "account_owner_id" => "owner",
      "company_id" => "name"
    }

    Map.get(column, field, field) in columns
  end

  defp visible?(_, _), do: true
end
