defmodule Crm.OpportunityViews do
  @moduledoc "In-transaction projection so a successful edit is immediately visible. Only the current definition is retained."
  use Crm.Contracts.OpportunityViews, read_model: :opportunity_views
  import Ecto.Query
  alias Crm.{Authorizer, ReadModels, Repo}
  alias Crm.OpportunityViews.Definition
  alias EhosContract.Personal
  @table "opportunity_views"
  @context "crm.opportunity_views"

  @impl true
  def opportunity_view_saved(e), do: project(e)
  @impl true
  def opportunity_view_revised(e), do: project(e)

  defp path(e), do: "#{e.opportunity_view_id}.#{e.revision}.#{e.shared}"

  defp project(%{definition: %EhosContract.Erased{}} = e) do
    Repo.delete_all(from v in @table, where: v.opportunity_view_id == ^e.opportunity_view_id)
    :ok
  end

  defp project(e) do
    subject = {:workspace_member, e.author_id}
    {:ok, keys} = Personal.for_writing(Repo, Personal.prepare(Repo, [subject]))
    sealed = Personal.sealer(keys, @context).(path(e), subject, e.definition)

    row =
      Map.take(e, [:opportunity_view_id, :author_id, :revision, :shared])
      |> Map.put(:sealed, sealed)

    Repo.insert_all(@table, [row],
      on_conflict: {:replace, [:revision, :shared, :sealed]},
      conflict_target: [:opportunity_view_id]
    )

    :ok
  end

  @impl true
  def forget(:workspace_member, id) do
    Repo.delete_all(from v in @table, where: v.author_id == ^id)
    :ok
  end

  @impl true
  def reset do
    Repo.delete_all(@table)
    :ok
  end

  @spec allowed?(term(), String.t()) :: boolean()
  def allowed?(actor, name),
    do:
      Enum.all?(
        [name | ~w(crm.list_opportunities crm.find_opportunity)],
        &Authorizer.direct?(actor, &1)
      )

  @spec companies?(term()) :: boolean()
  def companies?(actor),
    do: Enum.all?(~w(crm.list_companies crm.find_company), &Authorizer.direct?(actor, &1))

  defp ready?(names),
    do:
      not Repo.exists?(
        from s in EhosContract.SubscriptionRecord,
          where: s.name in ^names and s.status != "running"
      )

  @spec ready?() :: boolean()
  def ready?,
    do:
      ready?(
        ~w(crm.opportunity_views:read_model:opportunity_views crm.opportunities:read_model:opportunities)
      )

  # List queries can only return rows. Check dependencies before dispatch so
  # callers can distinguish a projection outage from a legitimate empty page.
  @spec list_ready?(struct()) :: boolean()
  def list_ready?(actor) do
    ReadModels.consistent(fn ->
      ready?() and
        (not companies?(actor) or ready?(~w(crm.companies:read_model:companies)) or
           not visible_company_filter?(actor))
    end)
  end

  defp visible_company_filter?(actor) do
    Enum.any?(batches(actor), fn batch ->
      Enum.any?(batch, fn {_, company} -> is_binary(company) end)
    end)
  end

  defp active?(actor, %{"company_id" => id}) do
    companies?(actor) and ready?(~w(crm.companies:read_model:companies)) and
      match?(%{deleted_at: nil}, ReadModels.get(Crm.Companies.CompaniesTable.table(), id))
  end

  defp active?(_, %{"stages" => _}), do: true
  defp active?(_, _), do: false

  defp visible(actor) do
    from v in @table,
      where: v.shared == true or v.author_id == ^actor.subject,
      order_by: v.opportunity_view_id,
      select: map(v, [:opportunity_view_id, :author_id, :revision, :shared, :sealed])
  end

  defp lookup(actor, id) when is_binary(id),
    do: Repo.one(from v in visible(actor), where: v.opportunity_view_id == ^id)

  defp lookup(_, _), do: nil

  defp open(nil), do: nil

  defp open(row) do
    open(row, opener([row]))
  end

  defp opener(rows) do
    subjects = rows |> Enum.map(&{:workspace_member, &1.author_id}) |> Enum.uniq()
    Personal.opener(Personal.for_reading(Repo, subjects), @context)
  end

  defp open(row, decrypt) do
    subject = {:workspace_member, row.author_id}

    with {:ok, json} <- decrypt.(path(row), subject, row.sealed),
         %{} <- Definition.parse(json) do
      struct!(
        Row,
        Map.merge(Map.delete(row, :sealed), %{
          definition: json,
          label: "View " <> String.slice(row.opportunity_view_id, 0, 8)
        })
      )
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @spec current(term(), String.t()) :: Row.t() | nil
  def current(actor, id) do
    if allowed?(actor, "crm.resolve_opportunity_view"), do: readable(actor, id)
  end

  defp readable(actor, id) do
    with true <- ready?(),
         %{} = row <- open(lookup(actor, id)),
         true <- active?(actor, Definition.parse(row.definition)) do
      row
    else
      _ -> nil
    end
  end

  @spec access?(struct(), String.t(), map()) :: boolean()
  def access?(actor, name, p) do
    allowed?(actor, name) and
      (companies?(actor) or
         (not company_filter?(p["definition"]) and
            not stored_company?(actor, p["opportunity_view_id"])))
  end

  defp company_filter?(json), do: match?(%{"company_id" => _}, Definition.parse(json))

  defp stored_company?(actor, id) do
    case open(lookup(actor, id)) do
      nil -> false
      row -> company_filter?(row.definition)
    end
  end

  @spec available?(struct(), map()) :: boolean()
  def available?(actor, p) do
    ready?() and active?(actor, Definition.parse(p.definition)) and
      (not Map.has_key?(p, :expected_revision) or
         not is_nil(readable(actor, p.opportunity_view_id)))
  end

  @spec list(struct(), map()) :: [Row.t()]
  def list(actor, %{page: page, page_size: size}) when page > 0 and size in 1..100 do
    ReadModels.consistent(fn ->
      if allowed?(actor, "crm.list_opportunity_views") and list_ready?(actor) do
        batches(actor)
        |> Stream.flat_map(&active_views(actor, &1))
        |> Stream.drop((page - 1) * size)
        |> Enum.take(size)
      else
        []
      end
    end)
  end

  def list(_, _), do: []

  defp batches(actor) do
    Stream.unfold("", fn last ->
      case Repo.all(from v in visible(actor), where: v.opportunity_view_id > ^last, limit: 100) do
        [] -> nil
        rows -> {decode_batch(rows), List.last(rows).opportunity_view_id}
      end
    end)
  end

  defp active_views(actor, decoded) do
    ids = for {_, id} <- decoded, is_binary(id), do: id

    active =
      if ids != [] and companies?(actor),
        do: Crm.Companies.CompaniesTable.active_ids(ids),
        else: MapSet.new()

    for {v, id} <- decoded, is_nil(id) or MapSet.member?(active, id), do: v
  end

  defp decode_batch(rows) do
    decrypt = opener(rows)

    for row <- rows,
        %{} = view <- [open(row, decrypt)],
        do: {view, Jason.decode!(view.definition)["company_id"]}
  end

  @spec matches?(struct(), String.t(), String.t(), map()) :: boolean()
  def matches?(actor, id, name, p) do
    ReadModels.consistent(fn ->
      with true <- access?(actor, name, p),
           %{} = record <-
             Repo.one(
               from(e in EhosContract.Event,
                 where: e.command_id == ^id and e.contract == @context
               ),
               log: false
             ),
           e = EhosContract.Consumer.decode!(record),
           true <- e.author_id == actor.subject,
           true <- active?(actor, Definition.parse(e.definition)),
           %{} <- readable(actor, e.opportunity_view_id) do
        original = %{"definition" => e.definition, "shared" => e.shared}

        if name == "crm.save_opportunity_view" do
          Map.put_new(p, "shared", false) === original and e.revision == 1
        else
          p ===
            Map.merge(original, %{
              "opportunity_view_id" => e.opportunity_view_id,
              "expected_revision" => e.revision - 1
            })
        end
      else
        _ -> false
      end
    end)
  end
end
