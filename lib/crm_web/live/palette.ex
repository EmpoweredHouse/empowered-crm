defmodule CrmWeb.Live.Palette do
  @moduledoc "Session-bound navigation and record search shared by the signed-in pages."

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView

  alias CrmWeb.{ContractCall, Navigation, RecordSearch}

  @derive {Inspect, only: [:status]}
  defstruct [:search, :notice, status: :ready, links: [], forms: [], revision: 0]

  @spec attach(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def attach(socket, params) do
    form = Enum.find(Navigation.forms(socket.assigns.actor), &(&1.view == socket.view))

    create? =
      params["create"] == "1" and params["trash"] != "true" and
        not is_nil(form)

    socket
    |> assign(:palette, nil)
    |> assign(:open_create?, create?)
    |> attach_hook(:palette, :handle_event, &event/3)
    |> attach_hook(:palette, :handle_async, &complete/3)
    |> open_form(if(create?, do: form))
  end

  defp open_form(socket, nil), do: socket

  # Consume the one-shot intent on the connected mount. Replacing only the new
  # entry preserves the referring preview and keeps the mounted form intact.
  defp open_form(socket, form) do
    socket = focus(socket, form)

    if connected?(socket) do
      attach_hook(socket, :consume_create, :handle_params, fn
        %{"create" => "1"} = params, uri, socket ->
          query = Plug.Conn.Query.encode(Map.delete(params, "create"))
          path = if query == "", do: form.path, else: form.path <> "?" <> query

          if socket.view not in [CrmWeb.CompaniesLive, CrmWeb.PeopleLive] ||
               URI.parse(uri).query == "create=1",
             do: {:halt, push_patch(socket, to: path, replace: true)},
             else: {:cont, assign(socket, :adding, false)}

        _, _, socket ->
          {:cont, detach_hook(socket, :consume_create, :handle_params)}
      end)
    else
      socket
    end
  end

  defp event("palette:close", _, socket), do: {:halt, close(socket)}

  defp event("palette:open", %{"revision" => revision}, socket) when is_integer(revision) do
    {:halt, socket |> close() |> refresh(%__MODULE__{revision: revision}, :open)}
  end

  defp event("palette:" <> action, params, socket) do
    case socket.assigns.palette do
      nil -> {:halt, socket}
      state -> {:halt, handle(action, params, state, socket)}
    end
  end

  defp event(_, _, socket), do: {:cont, socket}

  defp close(socket), do: socket |> cancel_async(:palette) |> assign(:palette, nil)

  defp handle("input", params, state, socket) do
    term = params["term"]
    revision = if is_integer(params["revision"]), do: params["revision"], else: state.revision + 1
    fresh = %__MODULE__{revision: revision}
    socket = cancel_async(socket, :palette)

    cond do
      not is_binary(term) or byte_size(term) > 128 or not String.valid?(term) ->
        assign(socket, :palette, %{
          fresh
          | status: :invalid,
            notice: "Enter a shorter search (up to 128 bytes)."
        })

      String.trim(term) == "" ->
        refresh(socket, fresh, :open)

      true ->
        load(socket, fresh, term)
    end
  end

  defp handle("retry", _, %{status: :unavailable} = state, socket) do
    if state.search,
      do: load(socket, state, state.search.params.term),
      else: refresh(socket, state, :open)
  end

  defp handle("select", params, %{status: :ready} = state, socket) do
    refresh(socket, state, {:select, params})
  end

  defp handle(_, _, _, socket), do: socket

  defp load(socket, state, term) do
    session = socket.assigns.session
    pending = RecordSearch.new(term)

    socket
    |> assign(:palette, %__MODULE__{search: pending, revision: state.revision, status: :pending})
    |> start_async(:palette, fn ->
      # A new keystroke cancels this task before it touches EHOS or PostgreSQL.
      Process.sleep(180)
      RecordSearch.load(session, pending)
    end)
  end

  defp complete(:palette, result, socket) do
    case socket.assigns.palette do
      %{status: :pending} = state -> {:halt, receive_result(socket, state, result)}
      _ -> {:halt, socket}
    end
  end

  defp complete(_, _, socket), do: {:cont, socket}

  defp receive_result(socket, state, {:ok, reply}) do
    search = RecordSearch.accept(socket.assigns.session, state.search, reply)
    display(socket, state, search)
  end

  defp receive_result(socket, state, {:exit, _}), do: fail(socket, state, :unavailable)

  defp refresh(socket, state, action) do
    subject = socket.assigns.actor.subject

    case ContractCall.actor(socket) do
      {:ok, %{subject: ^subject} = actor} -> authorized(socket, state, actor, action)
      {:ok, _} -> fail(socket, state, :expired)
      {:error, reason} when reason in [:expired, :signed_out] -> fail(socket, state, :expired)
      {:error, _} -> fail(socket, state, :unavailable)
    end
  end

  defp fail(socket, state, status) do
    search =
      if status == :unavailable && state.search, do: RecordSearch.new(state.search.params.term)

    assign(socket, :palette, %__MODULE__{status: status, revision: state.revision, search: search})
  end

  defp authorized(socket, state, actor, :open) do
    assign(socket, :palette, choices(%{state | status: :ready}, actor))
  end

  defp authorized(socket, state, actor, {:select, params}) do
    current = choices(state, actor)

    if state.search && actor != state.search.actor do
      load(socket, state, state.search.params.term)
    else
      select(socket, current, params)
    end
  end

  defp choices(state, actor) do
    term = if state.search, do: String.downcase(String.trim(state.search.params.term)), else: ""
    matches = &String.contains?(String.downcase(&1.label), term)
    links = Navigation.for_view(actor, nil).links

    %{
      state
      | links: Enum.filter(links, matches),
        forms: Enum.filter(Navigation.forms(actor), matches),
        notice: nil
    }
  end

  defp select(socket, state, %{"destination" => key}) do
    case Enum.find(state.links, &(to_string(&1.key) == key)) do
      nil -> stale(socket, state)
      entry -> push_navigate(socket, to: entry.path)
    end
  end

  defp select(socket, state, %{"create" => key}) do
    case Enum.find(state.forms, &(to_string(&1.key) == key)) do
      nil -> stale(socket, state)
      entry -> create(socket, entry, state.revision)
    end
  end

  defp select(socket, %{search: %{status: :ready} = search} = state, %{"kind" => key, "id" => id})
       when is_binary(id) do
    with {kind, {:ok, hits}} <- group(search, key),
         true <- Enum.any?(hits, &(&1.kind == kind and &1.id == id)) do
      {updated, result} = RecordSearch.open(socket.assigns.session, search, {kind, id})
      socket |> display(state, updated) |> navigate(result)
    else
      _ -> stale(socket, state)
    end
  end

  defp select(socket, %{search: %{status: :ready} = search} = state, %{"retry" => key}) do
    case group(search, key) do
      {kind, :unavailable} ->
        display(socket, state, RecordSearch.retry(socket.assigns.session, search, kind))

      _ ->
        stale(socket, state)
    end
  end

  defp select(socket, state, _), do: stale(socket, state)

  defp group(search, key),
    do: Enum.find(search.groups, fn {kind, _} -> to_string(kind) == key end)

  defp display(socket, state, %{status: :ready, actor: actor} = search) do
    if socket.assigns.actor.subject == actor.subject do
      assign(socket, :palette, choices(%{state | search: search, status: :ready}, actor))
    else
      fail(socket, state, :expired)
    end
  end

  defp display(socket, state, search), do: fail(socket, state, search.status)

  defp navigate(socket, {:ok, path}), do: push_navigate(socket, to: path)
  defp navigate(socket, :stale), do: stale(socket, socket.assigns.palette)
  defp navigate(socket, _), do: socket

  defp stale(socket, state),
    do: assign(socket, :palette, %{state | notice: "That choice is no longer available."})

  defp create(socket, entry, revision) do
    if (socket.view == entry.view or
          (socket.view == CrmWeb.OpportunityBoardLive and entry.key == :opportunities)) and
         !socket.assigns[:trash] and socket.assigns.navigation.can_create? do
      # Input can supersede this request before focus arrives. The hook closes
      # the palette only when it accepts the matching focus event.
      socket |> assign(:adding, true) |> focus(entry, revision)
    else
      push_navigate(socket, to: entry.path <> "?create=1")
    end
  end

  defp focus(socket, entry, revision \\ 0),
    do: push_event(socket, "palette-focus", %{form: entry.form, revision: revision})
end
