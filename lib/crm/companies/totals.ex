defmodule Crm.Companies.Totals do
  @moduledoc "Unpaged directory membership and disjoint groups shared by both computed reads."
  import Ecto.Query
  alias Crm.Companies.CompanyDirectoryRows
  alias Crm.{Authorizer, Repo}
  alias Crm.Reporting.Conversion

  @spec allowed?(term()) :: boolean()
  def allowed?(actor),
    do:
      Enum.all?(
        ~w(crm.company_directory_totals crm.list_companies crm.find_company crm.page_companies),
        &Authorizer.direct?(actor, &1)
      )

  @spec select(map(), struct()) :: {:ok, list()} | :invalid
  def select(p, actor) do
    key = {actor, p.q, p.filter, p.in_trash, p.group_by}

    case Process.get(__MODULE__) do
      {^key, result} ->
        result

      {:capture, order} ->
        result = selection(p, actor, order)
        Process.put(__MODULE__, {key, result})
        result

      _ ->
        selection(p, actor)
    end
  end

  @doc "Share one selection across synchronous authorized reads and retain only its digest."
  @spec capture(map(), function()) :: {term(), binary()}
  def capture(%{sort: sort, dir: dir}, read) do
    # The table has already validated both choices against the directory catalogue.
    order = %{sort: String.to_existing_atom(sort), dir: String.to_existing_atom(dir)}
    Process.put(__MODULE__, {:capture, order})

    try do
      result = read.()
      {result, :crypto.hash(:sha256, :erlang.term_to_binary(Process.get(__MODULE__)))}
    after
      Process.delete(__MODULE__)
    end
  end

  defp selection(p, actor, order \\ %{}) do
    params =
      Map.merge(
        %{page: nil, page_size: nil, dir: nil, sort: nil},
        Map.take(p, [:q, :filter, :in_trash, :group_by])
      )
      |> Map.merge(order)

    with true <- ready?(),
         {:ok, page, query} <- CompanyDirectoryRows.selection(params, actor) do
      # Compare ordered identities, so editing a sort key matters only if a row moves.
      ordering = if params.sort, do: page.order, else: []

      query
      |> order_by(^ordering)
      |> grouped(p.group_by)
      |> Repo.all(log: false)
      |> validate(p.group_by, page.industry_nodes)
    else
      _ -> :invalid
    end
  end

  defp ready? do
    not Repo.exists?(
      from s in EhosContract.SubscriptionRecord,
        where: s.name == "crm.companies:read_model:companies" and s.status != "running"
    )
  end

  # The selection already joins qualifications once when filtering or grouping.
  defp grouped(query, key) do
    rows =
      from c in query,
        order_by: c.company_id,
        select: %{
          id: c.company_id,
          stored_id: c.data["company_id"],
          revenue: c.data["annual_revenue"]
        }

    if key in [:icp, :industry_id],
      do: select_merge(rows, [_, q], %{group: field(q, ^key)}),
      else: select_merge(rows, [c], %{group: c.account_owner_id})
  end

  defp validate(rows, dimension, nodes) do
    if Enum.uniq_by(rows, & &1.id) == rows and Enum.all?(rows, &valid_row?/1) and
         valid_groups?(dimension, rows, nodes), do: {:ok, rows}, else: :invalid
  end

  defp valid_row?(%{id: id, stored_id: id, revenue: nil}), do: true

  defp valid_row?(%{
         id: id,
         stored_id: id,
         revenue: %{"amount_micros" => n, "currency_code" => code}
       }),
       do: is_integer(n) and is_binary(code) and Crm.Values.CurrencyCode.iso_4217(code)

  defp valid_row?(_), do: false

  defp valid_groups?(:industry_id, companies, nodes) do
    ids = MapSet.new(nodes, & &1.industry_id)
    Enum.all?(companies, &(is_nil(&1.group) or MapSet.member?(ids, &1.group)))
  end

  defp valid_groups?(_, _, _), do: true

  @spec summaries(list(), atom(), function()) :: list()
  def summaries(rows, dimension, summarize) do
    footer = summarize.(%{dimension: :footer}, rows)
    [footer | groups(rows, dimension, summarize)]
  end

  defp groups(_, nil, _), do: []

  defp groups(rows, dimension, summarize) do
    field = if dimension == :owner, do: :account_owner_id, else: dimension

    for {key, members} <- Enum.sort(Enum.group_by(rows, & &1.group)) do
      summarize.(%{field => key, dimension: dimension}, members)
    end
  end

  @spec buckets(list()) :: {list(), list()}
  def buckets(lines) do
    sums =
      lines
      |> Enum.group_by(& &1.currency_code, & &1.amount_micros)
      |> Enum.sort()
      |> Enum.map(fn {code, ns} -> {code, Conversion.sum(ns)} end)

    {for({code, n} <- sums, is_integer(n), do: %{currency_code: code, amount_micros: n}),
     for({code, :incomplete} <- sums, do: code)}
  end
end

defmodule Crm.Companies.DirectoryTotals do
  @moduledoc "Revenue coverage and bounded subtotals in original currencies."
  use Crm.Contracts.Companies, query: :company_directory_totals
  alias Crm.Companies.Totals

  @impl true
  def company_directory_totals(p, %{actor: actor}) do
    Crm.ReadModels.consistent(fn ->
      with true <- Totals.allowed?(actor),
           {:ok, rows} <- Totals.select(p, actor),
           do: Totals.summaries(rows, p.group_by, &summary/2),
           else: (_ -> [])
    end)
  end

  defp summary(key, rows) do
    known =
      for %{revenue: r} <- rows,
          r != nil,
          do: %{amount_micros: r["amount_micros"], currency_code: r["currency_code"]}

    {amounts, overflow} = Totals.buckets(known)

    struct!(
      Row,
      Map.merge(key, %{
        company_count: length(rows),
        known_revenue_count: length(known),
        unknown_revenue_count: length(rows) - length(known),
        revenue_by_currency: amounts,
        overflow_currencies: overflow
      })
    )
  end
end
