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

  @spec dimensions(map()) :: [atom()]
  def dimensions(c), do: Enum.filter([:owner, :icp, :industry_id], &(to_string(&1) in c.columns))

  @spec load(map(), struct(), list(), atom()) :: {:ok, map(), map(), map() | nil} | :invalid
  def load(a, %{kind: :company, layout: "table"} = c, custom, dimension) do
    Crm.ReadModels.consistent(fn ->
      with true <- SavedDirectory.current?(a),
           true <- WorkspaceDirectory.current?(a, c),
           {:ok, ^custom} <- WorkspaceDirectory.columns(a, c),
           true <- is_nil(dimension) or dimension in dimensions(c),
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
      visible = if bound, do: fields, else: Enum.reject(fields, &Map.get(&1, :abv, false))
      cells = RecordValues.cells(a, visible, page.rows)

      table = %{
        summary_cut: cut,
        table_group: p.group_by,
        table_fields: visible,
        main_contacts: contacts(a.actor, controls, page.rows),
        selection: selection(a, page, cut, p.group_by, restart)
      }

      {:ok, page |> Map.merge(totals) |> Map.merge(table), cells}
    end
  end

  defp contacts(_, %{trash: true}, _), do: nil

  defp contacts(actor, _, rows) do
    if Crm.Authorizer.direct?(actor, "crm.find_company_main_contact") and
         Crm.Authorizer.companies?(actor) and Crm.Authorizer.people?(actor) do
      Map.new(rows, &{&1.company_id, contact(actor, &1)})
    end
  end

  defp contact(actor, %{company_id: id}) when is_binary(id) do
    case ContractCall.row(actor, "crm.find_company_main_contact", %{company_id: id}) do
      %{company_id: ^id, person_id: nil} -> "Unassigned"
      %{company_id: ^id, person_id: person} when is_binary(person) -> employee(actor, id, person)
      _ -> "Unavailable"
    end
  end

  defp contact(_, _), do: "Unavailable"

  defp employee(actor, company, person) do
    case ContractCall.row(actor, "crm.find_person", %{person_id: person}) do
      %{company_id: ^company, person_id: ^person, deleted_at: nil} = row ->
        CrmWeb.Live.Records.person_name(row)

      _ ->
        "Unavailable"
    end
  end

  @spec group_key(map(), map(), atom()) :: term()
  def group_key(_, _, nil), do: nil
  def group_key(row, _, :owner), do: row.account_owner_id

  def group_key(row, qualifications, dimension),
    do: qualifications[row.company_id].keys[dimension]

  defp selection(a, page, cut, group, restart) do
    {:ok, params} = a.request
    # Saved views regenerate editor node IDs when preview opens. Compare the applied criteria.
    members = Enum.map(page.rows, &{&1.company_id, group_key(&1, page.qualifications, group)})

    context =
      {a[:selection_origin] || Map.drop(params, ["preview", "focus"]),
       DirectoryControls.shared_fields(page.controls), page.controls.page, cut, group, members}

    scope = :crypto.hash(:sha256, :erlang.term_to_binary(context))

    case a.selection do
      %{scope: ^scope} = selection when not restart -> selection
      _ -> %{scope: scope, generation: Ecto.UUID.generate(), selected: MapSet.new()}
    end
  end

  @spec select(map(), map()) :: map()
  def select(%{selection: %{generation: gen} = selection, rows: rows}, %{
        "generation" => gen,
        "id" => id
      }) do
    ids = MapSet.new(rows, & &1.company_id)
    selected = selection.selected

    next =
      cond do
        id == "clear" -> MapSet.new()
        id == "all" and MapSet.equal?(ids, selected) -> MapSet.new()
        id == "all" -> ids
        not MapSet.member?(ids, id) -> selected
        MapSet.member?(selected, id) -> MapSet.delete(selected, id)
        true -> MapSet.put(selected, id)
      end

    %{selection | selected: next}
  end

  def select(a, _), do: a.selection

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
