defmodule CrmWeb.Directory do
  @moduledoc "Resolves private list URLs and loads one authorized page with its company labels."
  alias CrmWeb.{ContractCall, DirectoryControls, DirectorySnapshots, RecordQuery}
  alias CrmWeb.Live.Records

  @spec options(atom(), struct()) :: map()
  def options(:company, actor) do
    opts = Crm.DirectoryFields.qualify(DirectoryControls.options(:company, false), actor)

    tree =
      if "industry_id" in opts.fields and Crm.Companies.Qualifications.tree_ready?(),
        do: CrmWeb.Live.IndustrySettings.load(actor)

    if tree do
      Map.merge(opts, %{industries: tree.options, nodes: tree.nodes, tree_version: tree.version})
    else
      %{opts | fields: opts.fields -- ["industry_id"], columns: opts.columns -- ["industry_id"]}
    end
  end

  def options(kind, actor) do
    picker =
      kind == :person and Crm.Authorizer.companies?(actor) and
        ContractCall.can?(actor, "crm.page_companies") and
        not Map.has_key?(actor.scopes, "crm.page_companies")

    DirectoryControls.options(kind, picker)
  end

  @spec parse(String.t() | nil) :: {:ok, map()} | :invalid
  def parse(nil), do: {:ok, %{}}

  def parse(query) when byte_size(query) <= 512 do
    # Inspect the original pairs before Plug can collapse duplicates or arrays.
    pairs = String.split(query, "&")
    params = Map.new(URI.query_decoder(query))

    if length(pairs) == map_size(params) and Enum.all?(params, &valid?/1) and
         (not Map.has_key?(params, "focus") or Map.has_key?(params, "view")) and
         not (Map.has_key?(params, "view") and Map.has_key?(params, "trash")) and
         (not Map.has_key?(params, "create") or map_size(params) == 1),
       do: {:ok, params},
       else: :invalid
  end

  def parse(_), do: :invalid

  defp valid?({key, ref}) when key in ["view", "focus"],
    do: Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, ref)

  defp valid?({"preview", id}), do: Regex.match?(~r/\A[a-zA-Z0-9_-]{1,128}\z/, id)
  defp valid?({"trash", "true"}), do: true
  defp valid?({"create", "1"}), do: true
  defp valid?(_), do: false

  @spec resolve(map(), struct(), atom(), map()) :: {:ok, struct()} | :invalid
  def resolve(session, actor, kind, %{"view" => ref}),
    do: DirectorySnapshots.fetch(session, actor.subject, kind, ref)

  def resolve(_, actor, kind, params) do
    controls = DirectoryControls.default(kind, options(kind, actor))
    {:ok, %{controls | trash: params["trash"] == "true"}}
  end

  @spec load(map(), struct(), DirectoryControls.t()) :: {:ok, map()} | :invalid
  def load(session, actor, %{kind: :company} = controls),
    do: Crm.ReadModels.consistent(fn -> load_page(session, actor, controls) end)

  def load(session, actor, controls), do: load_page(session, actor, controls)

  defp load_page(session, actor, controls) do
    opts = options(controls.kind, actor)
    name = if controls.kind == :company, do: "crm.page_companies", else: "crm.page_people"

    with {:ok, params} <- DirectoryControls.query(controls, opts),
         true <- available?(controls),
         {:ok, rows} <- read(actor, name, params),
         {:ok, qualifications} <- qualifications(actor, opts, controls, rows),
         {:ok, next} <- more(actor, name, params, rows),
         {:ok, choices} <- choices(actor, opts, "", 1),
         {:ok, labels} <- labels(actor, opts, controls, rows, choices),
         {:ok, calendar} <- CrmWeb.DirectoryCalendar.load(session, actor, controls, rows),
         {:ok, ^actor} <- ContractCall.actor(session) do
      {:ok,
       %{
         qualifications: qualifications,
         controls: controls,
         opts: opts,
         rows: rows,
         calendar: calendar,
         more: next,
         companies: labels,
         choices: choices,
         lookup: "",
         lookup_page: 1
       }}
    else
      _ -> :invalid
    end
  end

  @spec available?(struct(), DirectoryControls.t()) :: boolean()
  def available?(actor, controls) do
    opts = options(controls.kind, actor)

    with {:ok, _} <- DirectoryControls.query(controls, opts),
         true <- available?(controls),
         {:ok, _} <- labels(actor, opts, controls, [], []) do
      true
    else
      _ -> false
    end
  end

  defp available?(%{kind: :company, filter: tree}) do
    not Enum.any?(
      DirectoryControls.nodes(tree),
      &(&1[:field] in ~w(icp employee_count industry_id))
    ) or Crm.Companies.Qualifications.complete?()
  end

  defp available?(_), do: true

  defp qualifications(_, _, _, []), do: {:ok, %{}}

  defp qualifications(actor, opts, %{kind: :company} = c, rows) do
    ids = Enum.map(rows, & &1.company_id)

    if Enum.any?(c.columns, &(&1 in ~w(icp employee_count industry_id))) do
      with {:ok, values} <-
             ContractCall.query(actor, "crm.list_company_qualifications", %{
               record_ids: Enum.join(ids, ","),
               in_trash: c.trash
             }),
           true <- Enum.map(values, & &1.company_id) == ids do
        {:ok,
         Map.new(
           values,
           fn row ->
             display = CrmWeb.QualificationPanel.display(row, Map.get(opts, :nodes))
             keys = Map.take(row, [:icp, :industry_id])
             {row.company_id, Map.put(display, :keys, keys)}
           end
         )}
      else
        _ -> :invalid
      end
    else
      {:ok, %{}}
    end
  end

  defp qualifications(_, _, _, _), do: {:ok, %{}}

  defp more(actor, name, %{page: page} = params, rows) when length(rows) == 25 and page < 1000 do
    with {:ok, next} <- read(actor, name, %{params | page: page + 1}), do: {:ok, next != []}
  end

  defp more(_, _, _, _), do: {:ok, false}

  @spec choices(struct(), map(), String.t(), integer()) :: {:ok, list()} | :invalid
  def choices(_, %{picker: false}, _, _), do: {:ok, []}

  def choices(actor, _, term, page) when byte_size(term) <= 128 and page in 1..1000 do
    with false <- String.contains?(term, <<0>>),
         {:ok, rows} <-
           read(actor, "crm.page_companies", %{q: Records.blank(term), page: page, page_size: 25}) do
      {:ok, Enum.map(rows, &choice/1)}
    else
      _ -> :invalid
    end
  end

  def choices(_, _, _, _), do: :invalid

  defp choice(row), do: {Records.name(row.name, "Unnamed company"), row.company_id}

  defp labels(_, %{picker: false}, _, _, _), do: {:ok, %{}}

  defp labels(actor, _, controls, rows, choices) do
    known = Map.new(choices, fn {name, id} -> {id, name} end)

    selected =
      for %{field: "company_id", op: "eq", value: id} <- DirectoryControls.nodes(controls.filter),
          do: id

    required = Enum.reject([controls.company | selected], &is_nil/1)
    ids = Enum.uniq(required ++ Enum.map(rows, & &1.company_id)) -- [nil | Map.keys(known)]

    with {:ok, labels} <- resolve_labels(actor, ids, known),
         true <- Enum.all?(required, &Map.has_key?(labels, &1)) do
      {:ok, labels}
    else
      _ -> :invalid
    end
  end

  defp resolve_labels(_, [], known), do: {:ok, known}

  defp resolve_labels(actor, ids, known) do
    {batch, rest} = Enum.split(ids, 25)
    filter = Jason.encode!(%{or: Enum.map(batch, &%{field: "company_id", op: "eq", value: &1})})

    with true <- byte_size(filter) <= 4096,
         {:ok, rows} <- read(actor, "crm.page_companies", %{filter: filter}) do
      resolve_labels(
        actor,
        rest,
        Map.merge(known, Map.new(rows, &{&1.company_id, elem(choice(&1), 0)}))
      )
    else
      _ -> :invalid
    end
  end

  defp read(actor, name, params) do
    case RecordQuery.current().read(actor, name, params) do
      {:ok, rows} when is_list(rows) and length(rows) <= 25 ->
        if Enum.all?(rows, &row?(&1, name)), do: {:ok, rows}, else: :invalid

      _ ->
        :invalid
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> :invalid
  end

  defp row?(
         %{
           company_id: id,
           name: _,
           domain_name: _,
           annual_revenue: _,
           account_owner_id: _,
           added_at: _
         },
         "crm.page_companies"
       ),
       do: is_binary(id)

  defp row?(
         %{person_id: id, name: _, company_id: _, emails: _, job_title: _, added_at: _},
         "crm.page_people"
       ),
       do: is_binary(id)

  defp row?(_, _), do: false
end
