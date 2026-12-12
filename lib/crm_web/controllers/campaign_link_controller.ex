defmodule CrmWeb.CampaignLinkController do
  @moduledoc """
  The links in a campaign's message, public, with no credential and outside `/api`: the opened
  image, a link's redirect and the unsubscribe page. Each token is signed for its delivery
  (`CrmWeb.CampaignLinks`), and what it records (`:recipient`): an open and a click keyed by the
  delivery, so a second records nothing more; an unsubscribe only of a person who is not, asked
  under the engine's append lock, since one brought back may unsubscribe again from the same
  message. A forged token gets nothing.
  """

  use CrmWeb, :controller

  import Ecto.Query, only: [from: 2]

  alias Crm.Campaigns.Tables
  alias Crm.Contracts.Campaigns.Events, as: E
  alias CrmWeb.CampaignLinks
  alias EhosContract.Actor

  # A transparent image of one pixel.
  @pixel Base.decode64!("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")

  @doc "The image a message shows: records the first open."
  def open(conn, %{"token" => token}) do
    with {:ok, {:open, id}} <- CampaignLinks.verify(token), %{state: :sent} = d <- delivery(id) do
      record(%E.MessageOpened{delivery_id: id, campaign_id: d.campaign_id}, "open:" <> id)
    end

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("image/gif")
    |> send_resp(200, @pixel)
  end

  @doc "A link of the message: records the first click, then goes where the message said."
  def click(conn, %{"token" => token}) do
    case CampaignLinks.verify(token) do
      {:ok, {:click, id, target}} ->
        with %{state: :sent} = d <- delivery(id),
             do:
               record(%E.LinkClicked{delivery_id: id, campaign_id: d.campaign_id}, "click:" <> id)

        redirect(conn, external: target)

      _forged ->
        conn |> put_status(404) |> text("This link is not valid.")
    end
  end

  @doc "The unsubscribe page: asks, so a mail scanner's visit unsubscribes nobody."
  def unsubscribe(conn, %{"token" => token}) do
    case CampaignLinks.verify(token) do
      {:ok, {:unsubscribe, _id}} -> html(conn, page(token, false))
      _forged -> conn |> put_status(404) |> text("This link is not valid.")
    end
  end

  @doc "Unsubscribes the delivery's person, unless they are already."
  def confirm(conn, %{"token" => token}) do
    with {:ok, {:unsubscribe, id}} <- CampaignLinks.verify(token), %{} = d <- delivery(id) do
      # No key: a person a member brought back may unsubscribe again from the same message, and a
      # key is kept for ever. A recording is not held to the lifecycle, so whether the person is
      # unsubscribed already is asked under the append lock, in the recording's transaction: two
      # clicks at once record one.
      {:ok, _} =
        Crm.Repo.transaction(fn ->
          :ok = EhosContract.Store.lock(Crm.Repo)

          unless Crm.Repo.exists?(from_suppressions(d.person_id)),
            do:
              {:ok, _} =
                EhosContract.record(
                  Crm.Contracts.Campaigns,
                  %E.Unsubscribed{person_id: d.person_id, campaign_id: d.campaign_id},
                  actor: Actor.system(:recipient)
                )
        end)

      html(conn, page(token, true))
    else
      _forged -> conn |> put_status(404) |> text("This link is not valid.")
    end
  end

  defp from_suppressions(person),
    do: from(s in "campaign_suppressions", where: s.person_id == ^person)

  defp delivery(id), do: Crm.ReadModels.get(Tables.deliveries(), id)

  defp record(event, key) do
    EhosContract.record(Crm.Contracts.Campaigns, event,
      actor: Actor.system(:recipient),
      idempotency_key: key
    )
  end

  defp page(token, done) do
    action = Phoenix.HTML.html_escape("/c/u/#{token}") |> Phoenix.HTML.safe_to_string()
    csrf = Plug.CSRFProtection.get_csrf_token()

    body =
      if done,
        do: "<p>You are unsubscribed. No campaign will be sent to you again.</p>",
        else: """
        <p>Stop receiving these emails?</p>
        <form method="post" action="#{action}">
          <input type="hidden" name="_csrf_token" value="#{csrf}">
          <button type="submit">Unsubscribe</button>
        </form>
        """

    "<!doctype html><html><head><meta charset=\"utf-8\"><title>Unsubscribe</title></head><body>#{body}</body></html>"
  end
end
