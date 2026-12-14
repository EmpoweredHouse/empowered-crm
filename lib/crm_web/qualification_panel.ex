defmodule CrmWeb.QualificationPanel do
  @moduledoc "Independent company assessments with review tokens bound to the viewer and original revisions."
  use CrmWeb, :html
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]
  alias CrmWeb.{ContractCall, Endpoint}
  alias CrmWeb.Live.IndustrySettings
  alias Crm.Companies.Qualifications
  @salt "company qualification v1"
  @fields [
    {"icp", "ICP", :icp, :icp_revision},
    {"employee_count", "Employees", :employee_count, :employee_count_revision},
    {"industry", "Industry", :industry_id, :industry_revision}
  ]

  @spec display(map(), map() | nil) :: map()
  def display(row, nodes) do
    %{
      "icp" => %{true => "Yes", false => "No", nil => "Unknown"}[row.icp],
      "employee_count" =>
        if(is_nil(row.employee_count), do: "Unknown", else: to_string(row.employee_count)),
      "industry_id" => industry(row, nodes)
    }
  end

  defp industry(%{industry_revision: nil}, _), do: nil
  defp industry(_, nil), do: nil
  defp industry(%{industry_id: nil}, _), do: "Unknown"

  defp industry(row, nodes) do
    case nodes[row.industry_id] do
      nil -> "Unavailable"
      node -> IndustrySettings.path(nodes, node) <> if(node.archived, do: " (archived)", else: "")
    end
  end

  @spec attach(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def attach(socket) do
    if connected?(socket), do: schedule()

    socket
    |> assign(qualification_message: nil, qualification: nil)
    |> attach_hook(:qualification_check, :handle_info, &check/2)
    |> attach_hook(:qualification_access, :handle_event, fn _, _, s -> {:cont, refresh(s)} end)
  end

  defp schedule, do: Process.send_after(self(), :qualification_check, 30_000)

  defp check(:qualification_check, socket) do
    schedule()
    {:halt, refresh(socket)}
  end

  defp check(_, s), do: {:cont, s}

  @spec refresh(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def refresh(socket) do
    %{company_id: id, actor: %{subject: subject}, company: company} = socket.assigns

    state =
      with {:ok, %{subject: ^subject} = actor} <- ContractCall.actor(socket),
           true <-
             not is_nil(company) and
               Qualifications.allowed?(actor, "crm.list_company_qualifications") do
        Crm.ReadModels.consistent(fn ->
          load(actor, id, company.deleted_at != nil, socket.assigns.qualification)
        end)
      else
        _ -> nil
      end

    assign(socket, :qualification, state)
  end

  defp load(actor, id, trash, prior) do
    with {:ok, [row]} <-
           ContractCall.query(actor, "crm.list_company_qualifications", %{
             record_ids: id,
             in_trash: trash
           }) do
      tree =
        if row.industry_revision != nil and Qualifications.tree_ready?(),
          do: IndustrySettings.load(actor)

      values = display(row, tree && tree.nodes)

      fields =
        for {key, label, col, rev} <- @fields, values[to_string(col)] != nil do
          value = Map.fetch!(row, col)
          set = "crm.set_company_" <> key
          clear = "crm.clear_company_" <> key

          base = %{
            company_id: id,
            expected_revision: Map.fetch!(row, rev),
            expected_lifecycle_revision: row.lifecycle_revision
          }

          attrs =
            if key == "industry",
              do: Map.put(base, :expected_tree_version, tree.version),
              else: base

          draft = if is_map(prior), do: prior.drafts[key]

          %{
            key: key,
            label: label,
            current: values[to_string(col)],
            set:
              if(not trash and Qualifications.allowed?(actor, set),
                do: draft || form(actor, set, attrs, value)
              ),
            clear:
              if(not trash and not is_nil(value) and Qualifications.allowed?(actor, clear),
                do: form(actor, clear, base, nil)
              )
          }
        end

      drafts =
        Map.new(
          for f <- fields, f.set && is_map(prior) && prior.drafts[f.key], do: {f.key, f.set}
        )

      %{fields: fields, options: if(tree, do: tree.options, else: []), drafts: drafts}
    else
      _ -> :unavailable
    end
  end

  defp form(actor, name, attrs, value) do
    token =
      Phoenix.Token.encrypt(Endpoint, @salt, {actor.subject, name, attrs, Ecto.UUID.generate()})

    to_form(%{"submission" => token, "value" => to_string(value)}, as: :qualification)
  end

  @spec handle(Phoenix.LiveView.Socket.t(), binary(), map()) :: Phoenix.LiveView.Socket.t()
  def handle(socket, "reload-qualification", _) do
    socket |> assign(qualification: nil, qualification_message: nil) |> refresh()
  end

  def handle(socket, event, %{"qualification" => %{"submission" => token} = p})
      when is_binary(token) do
    %{actor: %{subject: subject}, company_id: id, qualification: state} = socket.assigns

    with %{fields: fields} <- state,
         {:ok, {^subject, name, %{company_id: ^id} = attrs, key}} <-
           Phoenix.Token.decrypt(Endpoint, @salt, token),
         {:ok, %{subject: ^subject} = actor} <- ContractCall.actor(socket),
         true <- Qualifications.allowed?(actor, name),
         true <- is_nil(socket.assigns.company.deleted_at),
         field when not is_nil(field) <-
           Enum.find(
             fields,
             &(name in ["crm.set_company_" <> &1.key, "crm.clear_company_" <> &1.key])
           ) do
      draft = remember(socket, field, name, p)
      submit(draft, event, name, attrs, key, p)
    else
      _ -> changed(socket)
    end
  end

  def handle(socket, _, _), do: changed(socket)

  defp changed(socket),
    do:
      socket
      |> assign(qualification_message: "Access or form changed. Review the current values.")
      |> refresh()

  defp remember(socket, field, "crm.set_company_" <> key, %{"value" => v} = p)
       when is_binary(v) and byte_size(v) <= 128 do
    state = socket.assigns.qualification
    form = to_form(Map.take(p, ["value", "submission"]), as: :qualification)

    fields =
      Enum.map(state.fields, fn f -> if f.key == field.key, do: %{f | set: form}, else: f end)

    assign(socket, :qualification, %{
      state
      | fields: fields,
        drafts: Map.put(state.drafts, key, form)
    })
  end

  defp remember(socket, _, _, _), do: socket
  defp submit(s, "draft-qualification", _, _, _, _), do: assign(s, :qualification_message, nil)

  defp submit(s, "save-qualification", name, attrs, key, p) do
    with {:ok, value} <- input(name, p),
         {:ok, _} <- ContractCall.command(s, name, Map.merge(attrs, value), key) do
      field = String.split(name, "_company_") |> List.last()
      state = s.assigns.qualification

      s
      |> assign(
        qualification_message: "Qualification saved.",
        qualification: %{state | drafts: Map.delete(state.drafts, field)}
      )
      |> refresh()
    else
      {:error, message} -> assign(s, :qualification_message, message)
    end
  end

  defp input("crm.clear_company_" <> _, _), do: {:ok, %{}}

  defp input("crm.set_company_icp", %{"value" => v}) when v in ["true", "false"],
    do: {:ok, %{icp: v == "true"}}

  defp input("crm.set_company_industry", %{"value" => v}) when byte_size(v) in 1..128,
    do: {:ok, %{industry_id: v}}

  defp input("crm.set_company_employee_count", %{"value" => v}) when is_binary(v) do
    if Regex.match?(~r/\A[0-9]{1,19}\z/, v) and String.to_integer(v) <= 9_223_372_036_854_775_807,
      do: {:ok, %{employee_count: String.to_integer(v)}},
      else: {:error, "Enter a whole number from 0 to 9223372036854775807."}
  end

  defp input(_, _), do: {:error, "Choose a value before saving."}

  @spec panel(map()) :: Phoenix.LiveView.Rendered.t()
  def panel(assigns) do
    ~H"""
    <section
      :if={@state}
      id="company-qualification"
      aria-labelledby="qualification-title"
      class="space-y-3 py-4"
    >
      <h3 id="qualification-title" class="font-semibold">Qualification</h3>
      <p :if={@state == :unavailable} role="alert">Qualifications are unavailable.</p>
      <p :if={@message} role="status">{@message}</p>
      <%= if is_map(@state) do %>
        <div :for={f <- @state.fields} class="space-y-1">
          <p id={"current-"<>f.key}><span class="text-fg-secondary">{f.label}</span> · {f.current}</p>
          <div class="flex flex-wrap gap-2">
            <.form
              :if={f.set}
              for={f.set}
              id={"set-"<>f.key}
              phx-submit="save-qualification"
              phx-change="draft-qualification"
              class="flex min-w-0 flex-wrap gap-2"
            >
              <input type="hidden" name="qualification[submission]" value={f.set[:submission].value} />
              <input
                :if={f.key == "employee_count"}
                name="qualification[value]"
                aria-label="Employees"
                class="input input-sm w-44"
                inputmode="numeric"
                maxlength="19"
                required
                value={f.set[:value].value}
              />
              <select
                :if={f.key != "employee_count"}
                name="qualification[value]"
                aria-label={f.label}
                class="select select-sm max-w-full"
                required
              >
                {Phoenix.HTML.Form.options_for_select(
                  [
                    {"Choose…", ""}
                    | if(f.key == "icp", do: [{"Yes", "true"}, {"No", "false"}], else: @state.options)
                  ],
                  f.set[:value].value
                )}
              </select>
              <button type="submit" class="btn btn-sm" aria-label={"Save "<>f.label}>Save</button>
            </.form>
            <.form :if={f.clear} for={f.clear} id={"clear-"<>f.key} phx-submit="save-qualification">
              <input
                type="hidden"
                name="qualification[submission]"
                value={f.clear[:submission].value}
              />
              <button type="submit" class="btn btn-sm btn-ghost" aria-label={"Clear "<>f.label}>Clear</button>
            </.form>
          </div>
        </div>
      <% end %>
      <button type="button" class="btn btn-sm btn-ghost" phx-click="reload-qualification">Reload qualifications and discard drafts</button>
    </section>
    """
  end
end
