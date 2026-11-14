defmodule CrmWeb.Live.LinkTargets do
  @moduledoc """
  The records a note or a task links to (`Crm.Links`): a company, a person or an opportunity,
  chosen from one list grouped by kind, whose values are `"<kind>:<id>"`. A note's and a task's
  pages show their links by name with `linked/1`, and send `"link"` and `"unlink"` with that
  value as `"record"`.
  """

  use Phoenix.Component

  import CrmWeb.CoreComponents
  import CrmWeb.RecordComponents

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  @doc "Assigns `:targets`, the active records by kind, and `:target_names`, by value."
  @spec assign_targets(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def assign_targets(socket) do
    targets = [
      {"Companies", "company",
       for(
         c <- ContractCall.rows(socket, "crm.list_companies"),
         do: {Records.name(c.name, "Unnamed company"), c.company_id}
       )},
      {"People", "person",
       for(
         p <- ContractCall.rows(socket, "crm.list_people"),
         do: {Records.person_name(p), p.person_id}
       )},
      {"Opportunities", "opportunity",
       for(
         o <- ContractCall.rows(socket, "crm.list_opportunities"),
         do: {Records.name(o.name, "Unnamed opportunity"), o.opportunity_id}
       )}
    ]

    socket
    |> assign(
      :target_options,
      for(
        {group, kind, rows} <- targets,
        rows != [],
        do: {group, for({n, id} <- rows, do: {n, "#{kind}:#{id}"})}
      )
    )
    |> assign(
      :target_names,
      for(
        {_group, kind, rows} <- targets,
        {name, id} <- rows,
        into: %{},
        do: {"#{kind}:#{id}", name}
      )
    )
  end

  @doc "The command fields of a target's value, `%{\"company_id\" => id}`, or nil."
  @spec fields(String.t() | nil) :: map() | nil
  def fields("company:" <> id), do: %{"company_id" => id}
  def fields("person:" <> id), do: %{"person_id" => id}
  def fields("opportunity:" <> id), do: %{"opportunity_id" => id}
  def fields(_other), do: nil

  @doc "The values of the records a row of notes or tasks is linked to."
  @spec of(map()) :: [String.t()]
  def of(row) do
    Enum.map(row.company_ids, &"company:#{&1}") ++
      Enum.map(row.person_ids, &"person:#{&1}") ++
      Enum.map(row.opportunity_ids, &"opportunity:#{&1}")
  end

  @doc "A record's page, from its value."
  @spec path(String.t()) :: String.t()
  def path("company:" <> id), do: "/companies/#{id}"
  def path("person:" <> id), do: "/people/#{id}"
  def path("opportunity:" <> id), do: "/opportunities/#{id}"

  @doc "The records a note or a task is linked to, with the controls to link and unlink."
  attr :links, :list, required: true
  attr :names, :map, required: true
  attr :options, :list, required: true
  attr :can_link, :boolean, default: false
  attr :can_unlink, :boolean, default: false

  def linked(assigns) do
    ~H"""
    <section id="links" class="flex flex-col gap-2">
      <.group_label class="px-2">
        Linked to <span class="tabular-nums">{length(@links)}</span>
      </.group_label>
      <.empty :if={@links == []} id="links-empty">No record yet.</.empty>
      <ul id="linked-records" class="flex flex-wrap gap-2 px-2">
        <li
          :for={link <- @links}
          id={"linked-#{String.replace(link, ":", "-")}"}
          class="flex items-center gap-1.5 rounded-md border border-line-soft bg-surface-3 py-1 pr-1 pl-2"
        >
          <.initial label={@names[link] || "?"} />
          <.link navigate={path(link)} class="hover:underline">
            {@names[link] || "A record in the trash"}
          </.link>
          <button
            :if={@can_unlink}
            id={"unlink-#{String.replace(link, ":", "-")}"}
            type="button"
            phx-click="unlink"
            phx-value-record={link}
            class="btn btn-ghost btn-xs"
            aria-label="Unlink"
          >
            <.icon name="hero-x-mark-micro" class="size-3" />
          </button>
        </li>
      </ul>
      <.form
        :if={@can_link}
        for={%{}}
        id="link-form"
        phx-submit="link"
        class="flex items-center gap-2 px-2 [&_.fieldset]:mb-0"
      >
        <div class="min-w-0 flex-1">
          <.input
            type="select"
            name="record"
            value=""
            prompt="Choose a record"
            options={@options}
            class="select select-sm w-full"
          />
        </div>
        <.button id="link-submit" class="btn btn-sm">Link</.button>
      </.form>
    </section>
    """
  end
end
