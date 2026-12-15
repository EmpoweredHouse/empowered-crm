defmodule CrmWeb.CompanyTableComponents do
  @moduledoc "Page-scoped company selection with independent summaries for all matching records."
  use CrmWeb, :html
  alias CrmWeb.{CompanyTable, DirectoryControls}
  alias CrmWeb.Live.Records

  @spec table(map()) :: Phoenix.LiveView.Rendered.t()
  def table(assigns) do
    assigns =
      assign(assigns,
        groups: groups(assigns),
        selected: MapSet.size(assigns.selection.selected),
        count: length(assigns.rows),
        footer: summary(assigns, :footer, nil)
      )

    ~H"""
    <section class="@container space-y-2" aria-label="Companies table">
      <div class="flex flex-wrap items-center justify-between gap-2 text-xs">
        <form id="company-group" phx-change="company-group" phx-auto-recover="ignore">
          <label class="flex items-center gap-2 font-medium">
            Group by
            <select name="dimension" class="select select-sm w-auto">
              <option value="" selected={is_nil(@dimension)}>None</option>
              <option
                :for={d <- CompanyTable.dimensions(@controls)}
                value={d}
                selected={d == @dimension}
              >
                {DirectoryControls.label(to_string(d))}
              </option>
            </select>
          </label>
        </form>
        <div class="flex items-center gap-2 tabular-nums">
          <span id="company-selection" role="status">Selected {@selected} of {@count} on this page</span>
          <button
            :if={@selected > 0}
            type="button"
            class="btn btn-xs"
            phx-click="company-select"
            phx-value-id="clear"
            phx-value-generation={@selection.generation}
          >Clear selection</button>
        </div>
      </div>
      <div
        :if={@rows != []}
        role="region"
        aria-label="Company columns"
        tabindex="0"
        class="overflow-x-auto rounded-lg border border-line-soft bg-surface-3 focus-visible:outline-2"
      >
        <table class="w-full border-separate border-spacing-0 text-left text-[13px]">
          <thead class="bg-surface-2 text-xs text-fg-secondary">
            <tr>
              <th scope="col" class="w-10">
                <.choice
                  id="company-select-page"
                  label={
                    if @selected == @count,
                      do: "Clear all companies on this page",
                      else: "Select all companies on this page"
                  }
                  value="all"
                  selection={@selection}
                  checked={
                    cond do
                      @selected == 0 -> "false"
                      @selected == @count -> "true"
                      true -> "mixed"
                    end
                  }
                />
              </th>
              <th
                :for={col <- @col}
                scope="col"
                aria-sort={
                  if col[:sort] == @sorting.sort,
                    do: if(@sorting.dir == "desc", do: "descending", else: "ascending")
                }
                class={[
                  "whitespace-nowrap border-l border-line-faint px-3 font-medium",
                  col[:num] && "text-right"
                ]}
              >
                <button
                  :if={col[:sort]}
                  type="button"
                  id={"sort-#{col.sort}"}
                  phx-click={@sorting.event}
                  phx-value-column={col.sort}
                  class="inline-flex h-10 items-center gap-1 hover:text-fg"
                >
                  {col.label}
                  <.icon
                    :if={col.sort == @sorting.sort}
                    class="size-3"
                    name={
                      if @sorting.dir == "desc",
                        do: "hero-chevron-down-micro",
                        else: "hero-chevron-up-micro"
                    }
                  />
                </button>
                <span :if={!col[:sort]}>{col.label}</span>
              </th>
              <th :if={@action != []} scope="col" class="px-3">Actions</th>
            </tr>
          </thead>
          <tbody id={@id}>
            <%= for group <- @groups do %>
              <tr :if={@dimension} class="bg-surface-2">
                <th
                  colspan={1 + length(@col) + if(@action == [], do: 0, else: 1)}
                  class="border-t border-line-soft text-left font-normal"
                >
                  <div class="sticky left-0 w-fit max-w-[98cqw] space-y-1 px-3 py-2 [overflow-wrap:anywhere]">
                    <strong>{DirectoryControls.label(to_string(@dimension))} ·
                    <bdi>{group.label}</bdi></strong>
                    <span :if={group.hint} dir="ltr" class="font-mono text-fg-secondary">{group.hint}</span>
                    <span class="ml-2 text-xs text-fg-secondary">{length(group.rows)} on this page</span>
                    <.totals summary={group.summary} title="All matches in group" />
                  </div>
                </th>
              </tr>
              <tr
                :for={row <- group.rows}
                id={@row_id.(row)}
                class={[
                  "hover:bg-surface-2 [&>td]:border-t [&>td]:border-line-faint",
                  MapSet.member?(@selection.selected, row.company_id) && "bg-surface-2"
                ]}
              >
                <td>
                  <.choice
                    id={"select-#{row.company_id}"}
                    value={row.company_id}
                    label={"Select #{Records.name(row.name, "Unnamed company")}"}
                    selection={@selection}
                    checked={to_string(MapSet.member?(@selection.selected, row.company_id))}
                  />
                </td>
                <td
                  :for={col <- @col}
                  phx-click={@row_click.(row)}
                  class={[
                    "h-11 min-w-24 max-w-80 cursor-pointer border-l px-3 py-1 [overflow-wrap:break-word] empty:after:content-['—']",
                    col[:num] && "text-right whitespace-nowrap tabular-nums"
                  ]}
                >
                  {render_slot(col, row)}
                </td>
                <td :if={@action != []} class="px-3">
                  <div class="flex gap-2">{render_slot(@action, row)}</div>
                </td>
              </tr>
            <% end %>
          </tbody>
        </table>
      </div>
      <.totals summary={@footer} title="All matches across all pages" id="company-footer" />
    </section>
    """
  end

  defp choice(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      role="checkbox"
      aria-label={@label}
      aria-checked={@checked}
      phx-click="company-select"
      phx-value-generation={@selection.generation}
      phx-value-id={@value}
      class="grid size-10 cursor-pointer place-items-center rounded-md focus-visible:outline-2 focus-visible:-outline-offset-2"
    >
      <span class={[
        "grid size-4 place-items-center rounded border border-line-strong",
        @checked != "false" && "bg-fg text-surface-1"
      ]}>
        <.icon
          :if={@checked != "false"}
          name={if @checked == "mixed", do: "hero-minus-micro", else: "hero-check-micro"}
          class="size-3.5"
        />
      </span>
    </button>
    """
  end

  defp groups(%{dimension: nil, rows: rows}), do: [%{rows: rows}]

  defp groups(a) do
    d = a.dimension
    key = &CompanyTable.group_key(&1, a.qualifications, d)
    buckets = Enum.group_by(a.rows, key)

    groups =
      for k <- Enum.uniq(Enum.map(a.rows, key)) do
        rows = buckets[k]

        label =
          if d == :owner,
            do: owner_label(k),
            else: a.qualifications[hd(rows).company_id][to_string(d)]

        %{key: k, label: label, rows: rows, summary: summary(a, d, k)}
      end

    counts = Enum.frequencies_by(groups, & &1.label)

    Enum.map(groups, fn group ->
      hint = group_hint(d, group.key, counts[group.label])
      Map.put(group, :hint, hint)
    end)
  end

  defp owner_label(nil), do: "Unassigned"

  defp owner_label(key) do
    key
    |> String.replace(~r/\p{Cf}/u, "")
    |> String.split(~r/[\s\p{Z}\p{Cc}]+/u, trim: true)
    |> case do
      [] -> "Blank owner ID"
      words -> Enum.join(words, " ")
    end
  end

  defp group_hint(:owner, nil, _), do: nil

  defp group_hint(:owner, key, _) do
    if key in ["Unassigned", "Blank owner ID"] or
         not Regex.match?(~r/\A[a-zA-Z0-9._@'+-]+(?: [a-zA-Z0-9._@'+-]+)*\z/, key) do
      quoted_owner_id(key)
    end
  end

  defp group_hint(_, _, 1), do: nil
  defp group_hint(_, nil, _), do: "(no assignment)"
  defp group_hint(_, key, _), do: "(ID #{key})"

  defp quoted_owner_id(key) do
    id =
      key
      |> Jason.encode!(escape: :unicode_safe)
      |> String.replace("\u007F", "\\u007F")
      |> String.replace(~r/ {2,}|(?<=^") | (?="$)/, fn spaces ->
        String.duplicate("\\u0020", byte_size(spaces))
      end)

    "(ID #{id})"
  end

  defp summary(a, dimension, key) do
    field = if dimension == :owner, do: :account_owner_id, else: dimension

    matches = fn row ->
      row.dimension == dimension and (dimension == :footer or Map.fetch!(row, field) === key)
    end

    revenue = Enum.find(a.directory_totals, matches)
    abv = Enum.find(a.abv_totals, matches)
    if revenue || abv, do: %{revenue: revenue, abv: abv, count: (revenue || abv).company_count}
  end

  defp totals(%{summary: nil} = assigns), do: ~H""

  defp totals(%{summary: s} = assigns) do
    assigns = assign(assigns, revenue: s.revenue, abv: s.abv, id: assigns[:id])

    ~H"""
    <div
      id={@id}
      class={[
        "space-y-1 text-xs leading-5 text-fg-secondary tabular-nums",
        @id && "rounded-lg border border-line-soft bg-surface-2 px-3 py-2"
      ]}
    >
      <p class="font-medium text-fg">
        {@title} · {@summary.count} {if @summary.count == 1, do: "company", else: "companies"}
      </p>
      <div :if={@revenue} class="flex flex-wrap gap-x-3">
        <span>Annual revenue · {@revenue.known_revenue_count} known · {@revenue.unknown_revenue_count} unknown</span>
        <strong :if={@revenue.unknown_revenue_count > 0 && @revenue.known_revenue_count > 0}>Known subtotals</strong>
        <strong :for={amount <- @revenue.revenue_by_currency} class="whitespace-nowrap text-fg">{Records.money(
          amount
        )}</strong>
        <span :for={code <- @revenue.overflow_currencies}>{code} withheld (overflow)</span>
      </div>
      <div :if={@abv} class="space-y-1">
        <div class="flex flex-wrap gap-x-3">
          <span>Confirmed-order ABV · as of {@abv.as_of} · {@abv.currency_code ||
            "No reporting currency"}</span>
          <span>{@abv.known_count} known · {@abv.unknown_count} unknown · {@abv.incomplete_count} incomplete</span>
          <strong :if={@abv.state == :known} class="text-fg">Total {money(@abv.total_micros, @abv)}</strong>
          <strong :if={@abv.state == :unknown}>Unknown</strong>
          <strong :if={@abv.state == :incomplete}>Full total withheld</strong>
          <strong :if={@abv.known_count > 0 && is_integer(@abv.known_subtotal_micros)}>Known subtotal {money(
            @abv.known_subtotal_micros,
            @abv
          )}</strong>
        </div>
        <div class="flex flex-wrap gap-x-3">
          <span :if={@abv.source_by_currency != []}>Source currencies</span>
          <span :for={amount <- @abv.source_by_currency} class="whitespace-nowrap">{Records.money(
            amount
          )}</span>
          <strong :if={@abv.source_incomplete}>Source amounts incomplete</strong>
          <strong :if={
            @abv.currency_code && !@abv.publication_date &&
              Enum.any?(@abv.source_by_currency, &(&1.currency_code != @abv.currency_code))
          }>ECB rate unavailable</strong>
          <span :if={@abv.publication_date}>ECB {@abv.publication_date}</span>
          <strong :if={@abv.delayed}>ECB rates delayed</strong>
          <strong :if={@abv.refresh_failed}>Rate refresh failed</strong>
        </div>
      </div>
    </div>
    """
  end

  defp money(n, row), do: Records.money(%{amount_micros: n, currency_code: row.currency_code})
end
