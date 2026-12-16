defmodule CrmWeb.Live.SignedIn do
  @moduledoc """
  The `on_mount` of the CRM's pages: the person signed in through EHOS, read from the browser's
  session as `EhosContract.Auth.Session.actor/1` gives them, assigned as `:actor`, beside the
  session map `:session` that `CrmWeb.ContractCall` reads them from again on every call. A
  person whose sign-in has ended is sent to sign in, as the `:signed_in` pipeline sends them.

  It also gives every page the person's favorites (`Crm.Favorites`), for the sidebar, named as
  the person may read them, and handles `"favorite"`, which stars a record or takes its star off.

  `:session` holds the browser's own token for its session row, never EHOS's tokens.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [redirect: 2, attach_hook: 4]

  alias Crm.Favorites
  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records
  alias CrmWeb.Navigation
  alias EhosContract.Auth.Session

  @kinds Favorites.kinds()

  @doc false
  def on_mount(:default, params, session, socket) do
    case Session.actor(session) do
      {:ok, actor} ->
        {:cont,
         socket
         |> assign(:actor, actor)
         |> assign(:navigation, Navigation.for_view(actor, socket.view))
         |> assign(:session, Map.take(session, [Session.session_key()]))
         |> CrmWeb.Live.DirectoryList.attach()
         |> CrmWeb.Live.Palette.attach(params)
         |> load_favorites()
         |> attach_hook(:workspace, :handle_event, &handle_event/3)}

      {:error, _reason} ->
        {:halt, redirect(socket, to: "/auth/ehos/sign-in")}
    end
  end

  defp handle_event("toggle_add", _params, socket) do
    if socket.assigns.navigation.can_create?, do: {:cont, socket}, else: {:halt, socket}
  end

  # Any kind a browser sends but those a member stars is ignored.
  defp handle_event("favorite", %{"kind" => kind, "id" => id}, socket)
       when is_binary(id) and kind in @kinds do
    member = socket.assigns.actor.subject

    if MapSet.member?(socket.assigns.favorite_keys, {kind, id}),
      do: Favorites.remove(member, kind, id),
      else: Favorites.add(member, kind, id)

    {:halt, load_favorites(socket)}
  end

  defp handle_event("favorite", _params, socket), do: {:halt, socket}
  defp handle_event(_event, _params, socket), do: {:cont, socket}

  @doc "Reads the person's favorites again."
  def load_favorites(socket) do
    keys = Favorites.list(socket.assigns.actor.subject)

    favorites =
      for {kind, id} <- keys, favorite = favorite(socket, kind, id), do: favorite

    socket
    |> assign(:favorite_keys, MapSet.new(keys))
    |> assign(:favorites, favorites)
  end

  defp favorite(socket, "company", id),
    do:
      named(
        ContractCall.row(socket, "crm.find_company", %{company_id: id}),
        "/companies/#{id}",
        &Records.name(&1.name, "Unnamed company")
      )

  defp favorite(socket, "person", id),
    do:
      named(
        ContractCall.row(socket, "crm.find_person", %{person_id: id}),
        "/people/#{id}",
        &Records.person_name/1
      )

  defp favorite(socket, "opportunity", id),
    do:
      named(
        ContractCall.row(socket, "crm.find_opportunity", %{opportunity_id: id}),
        "/opportunities/#{id}",
        &Records.name(&1.name, "Unnamed opportunity")
      )

  defp favorite(socket, "note", id),
    do:
      named(
        ContractCall.row(socket, "crm.find_note", %{note_id: id}),
        "/notes/#{id}",
        &Records.name(&1.title, "Untitled note")
      )

  defp favorite(socket, "task", id),
    do:
      named(
        ContractCall.row(socket, "crm.find_task", %{task_id: id}),
        "/tasks/#{id}",
        &Records.name(&1.title, "Untitled task")
      )

  defp favorite(socket, "dashboard", id),
    do:
      named(
        ContractCall.row(socket, "crm.find_dashboard", %{dashboard_id: id}),
        "/dashboards/#{id}",
        &Records.name(&1.title, "Untitled dashboard")
      )

  defp favorite(_socket, _kind, _id), do: nil

  defp named(nil, _path, _name), do: nil
  defp named(row, path, name), do: %{path: path, label: name.(row)}
end
