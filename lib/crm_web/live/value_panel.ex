defmodule CrmWeb.Live.ValuePanel do
  @moduledoc "Record editors bind a submission to the versions visible when the form opened."
  use CrmWeb, :html
  alias CrmWeb.RecordValues
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  @spec mount(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def mount(socket) do
    if connected?(socket), do: schedule()

    socket
    |> load(%{}, nil)
    |> attach_hook(:value_access, :handle_info, &check/2)
    |> attach_hook(:value_actions, :handle_event, &event/3)
  end

  defp schedule, do: Process.send_after(self(), :value_access, 15_000)

  defp load(socket, opts, message),
    do:
      assign(socket,
        values: RecordValues.load(socket.assigns, opts),
        value_key: Ecto.UUID.generate(),
        value_message: message
      )

  defp check(:value_access, socket) do
    schedule()
    opts = options(socket)
    state = RecordValues.load(socket.assigns, opts)

    if state == socket.assigns.values,
      do: {:halt, socket},
      else:
        {:halt,
         assign(socket,
           values: state,
           value_key: Ecto.UUID.generate(),
           value_message: "Record or access changed. Check the latest values."
         )}
  end

  defp check(_, socket), do: {:cont, socket}
  defp options(%{assigns: %{values: %{opts: opts}}}), do: opts
  defp options(_), do: %{}

  defp event("value:page", p, socket) do
    opts = %{
      status: if(p["status"] == "archived", do: :archived, else: :active),
      cursor: p["cursor"] || "start"
    }

    {:halt, load(socket, opts, nil)}
  end

  defp event("value:history", p, socket) do
    opts = Map.merge(options(socket), %{history: p["field"], before: p["before"] || "start"})
    {:halt, load(socket, opts, nil)}
  end

  defp event("value:" <> op, p, socket) do
    message =
      case RecordValues.submit(socket.assigns, op, p) do
        {:ok, _} -> "Saved."
        {:error, reason} -> reason
      end

    {:halt, load(socket, options(socket), message)}
  end

  defp event(_, _, socket) do
    if socket.assigns.values &&
         CrmWeb.ContractCall.actor(socket) != {:ok, socket.assigns.values.actor},
       do: {:cont, load(socket, %{}, nil)},
       else: {:cont, socket}
  end

  def panel(assigns) do
    ~H"""
    <section :if={@state} id="record-values" class="space-y-3 border-t px-2 py-4 text-sm">
      <h3 class="font-semibold">Custom fields</h3>
      <div :if={@state.history} class="flex gap-2">
        <.button phx-click="value:page" phx-value-status="active">Current</.button>
        <.button phx-click="value:page" phx-value-status="archived">Archived</.button>
      </div>
      <p role="status">{@message}</p>
      <p :if={@state.entries == []}>No fields to show.</p>
      <p
        :if={@state.entries != [] and @state.set and @state.status == :active}
        id="value-warning"
        class="text-fg-secondary"
      >
        Changes can remain in history indefinitely, even after clearing. Keep secrets, private correspondence and personal details about others out of these fields.
      </p>
      <article :for={e <- @state.entries} class="space-y-2 border-t pt-3 [overflow-wrap:anywhere]">
        <h4 class="font-medium">{e.field.name}</h4>
        <p :if={@state.status == :active} class="whitespace-pre-wrap" data-current>{e.label}</p>
        <form
          :if={@state.set && e.row}
          id={"value-#{e.field.field_id}-#{@submission}"}
          phx-submit="value:set"
          autocomplete="off"
          class="space-y-2"
        >
          <input type="hidden" name="field" value={e.field.field_id} />
          <input type="hidden" name="submission" value={@submission} />
          <label class="block">
            New value {e.constraints["currency"]}
            <select
              :if={e.field.field_type in [:boolean, :single_choice]}
              name="custom_value"
              required
              class="block w-full rounded border p-2"
            >
              <option value="">Choose a value</option>
              <option :for={o <- options_for(e)} value={o["id"]}>{o["label"]}</option>
            </select>
            <textarea
              :if={e.field.field_type == :text}
              name="custom_value"
              required
              class="block w-full rounded border p-2"
            />
            <input
              :if={e.field.field_type in [:number, :date, :money]}
              name="custom_value"
              type={if e.field.field_type == :date, do: "date", else: "text"}
              inputmode="decimal"
              required
              class="block w-full rounded border p-2"
            />
          </label>
          <.button type="submit" variant="primary">Save value</.button>
        </form>
        <.button
          :if={@state.clear && e.row && e.row.status == :set}
          phx-click="value:clear"
          phx-value-field={e.field.field_id}
          phx-value-submission={@submission}
        >Clear value</.button>
        <.button :if={@state.history} phx-click="value:history" phx-value-field={e.field.field_id}>History</.button>
        <div :if={e.changes != nil} data-history>
          <p :if={e.changes == []}>No readable changes.</p>
          <p :for={change <- e.changes}>
            Revision {change.revision} · {change.name} v{change.version} · {change.label}
          </p>
          <.button
            :if={length(e.changes) == 10}
            phx-click="value:history"
            phx-value-field={e.field.field_id}
            phx-value-before={List.last(e.changes).revision}
          >Older changes</.button>
        </div>
      </article>
      <.button :if={@state.cursor != "start"} phx-click="value:page" phx-value-status={@state.status}>First fields</.button>
      <.button
        :if={@state.next}
        phx-click="value:page"
        phx-value-status={@state.status}
        phx-value-cursor={@state.next}
      >More fields</.button>
    </section>
    """
  end

  defp options_for(%{field: %{field_type: :boolean}}),
    do: [%{"id" => "true", "label" => "True"}, %{"id" => "false", "label" => "False"}]

  defp options_for(e), do: e.constraints["options"]
end
