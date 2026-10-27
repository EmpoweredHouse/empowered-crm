defmodule Crm.Campaigns.Sender do
  @moduledoc """
  Sends the campaigns, as `:mailer`, once a minute (Oban's cron, `config/config.exs`):

  1. **Starts what is due**: a scheduled campaign whose time has come queues a delivery for each
     person on its list, then starts sending.
  2. **Sends within EHOS's caps**: at most 60 calls a minute, one per run of this job, and 1000
     messages a day, counted from the deliveries sent since midnight UTC. Each delivery is its own
     call, to its one recipient, so its links are its own. A person who unsubscribed, is gone or has
     no email is skipped; a cancelled campaign's queued deliveries are skipped too, and one
     left waiting, sending, failed.
  3. **Finishes** a campaign with nothing left to send: sent, or sent with errors.

  A delivery is recorded sending before the call, then sent with the relay's message id, or failed
  with the failure's kind. When EHOS sends nothing for a reason that holds for every message (no
  agreement, the day's messages sent, the limit a minute, EHOS unreachable), the run stops and the
  delivery waits, sending, for the next. After `:outcome_unknown` it is failed, never sent twice;
  so is one whose call began and whose outcome no run recorded (`campaign_sends_in_flight`), the
  run cut off on the way: the relay may have taken it.
  """

  use Oban.Worker, queue: :campaigns, max_attempts: 1, unique: [period: 50]

  import Ecto.Query

  alias Crm.Campaigns.{Message, Tables}
  alias Crm.Contracts.Campaigns.Events, as: E
  alias Crm.ReadModels
  alias EhOsContract.Actor

  require Logger

  @per_minute 60
  @cut_off 10 * 60
  @per_day 1000
  @stop [:not_agreed, :too_many_messages, :rate_limited, :unavailable, :mail_disabled, :not_asked]

  @doc "How many messages a day the campaigns may send."
  def per_day, do: @per_day

  @impl Oban.Worker
  def perform(_job) do
    start_due()
    skip_cancelled()
    send_queued()
    finish()
    :ok
  end

  defp start_due do
    now = DateTime.utc_now()

    from(c in "campaigns",
      where: c.status == "scheduled" and c.send_at <= ^now,
      select: c.campaign_id
    )
    |> ReadModels.repo().all()
    |> Enum.each(fn id ->
      campaign = ReadModels.get(Tables.campaigns(), id)
      list = ReadModels.get(Tables.lists(), campaign.list_id)
      members = (list && list.member_ids) || []

      for person <- members do
        record(
          %E.Queued{
            delivery_id: delivery_id(id, person),
            campaign_id: id,
            person_id: person
          },
          :mailer,
          "queue:" <> delivery_id(id, person)
        )
      end

      record(
        %E.SendingStarted{campaign_id: id, recipients: length(members)},
        :mailer,
        "start:" <> id
      )
    end)
  end

  # A cancelled campaign's queued deliveries are skipped; one a run left waiting, sending, may not
  # be skipped, and is failed.
  defp skip_cancelled do
    from(d in "campaign_deliveries",
      join: c in "campaigns",
      on: c.campaign_id == d.campaign_id,
      where: d.state in ["queued", "sending"] and c.status == "cancelled",
      select: {d.delivery_id, d.campaign_id, d.state}
    )
    |> ReadModels.repo().all()
    |> Enum.each(fn
      {id, campaign, "queued"} ->
        skip(id, campaign, :cancelled)

      {id, campaign, "sending"} ->
        fail(id, campaign, if(in_flight?(id), do: "outcome_unknown", else: "cancelled"))
        landed(id)
    end)
  end

  defp send_queued do
    budget = min(@per_minute, @per_day - sent_today())

    if budget > 0 do
      from(d in "campaign_deliveries",
        join: c in "campaigns",
        on: c.campaign_id == d.campaign_id,
        where: d.state in ["queued", "sending"] and c.status == "sending",
        order_by: [d.queued_at, d.delivery_id],
        limit: ^budget,
        select: d.delivery_id
      )
      |> ReadModels.repo().all()
      |> Enum.reduce_while(:ok, fn id, :ok ->
        send_one(ReadModels.get(Tables.deliveries(), id))
      end)
    end
  end

  defp sent_today do
    midnight = DateTime.new!(Date.utc_today(), ~T[00:00:00])

    from(d in "campaign_deliveries", where: d.state == "sent" and d.sent_at >= ^midnight)
    |> ReadModels.repo().aggregate(:count)
  end

  defp send_one(delivery) do
    %{delivery_id: id, campaign_id: campaign_id} = delivery

    case in_flight(id) do
      :cut_off ->
        fail(id, campaign_id, "outcome_unknown")
        landed(id)
        {:cont, :ok}

      :on_its_way ->
        {:cont, :ok}

      nil ->
        send_unless_suppressed(delivery)
    end
  end

  defp send_unless_suppressed(delivery) do
    %{delivery_id: id, campaign_id: campaign_id, person_id: person, state: state} = delivery

    if suppressed?(person),
      do: skip_and_go_on(id, campaign_id, :unsubscribed, state),
      else: send_to(delivery)
  end

  defp send_to(delivery) do
    %{delivery_id: id, campaign_id: campaign_id, person_id: person, state: state} = delivery

    case email(person) do
      :gone -> skip_and_go_on(id, campaign_id, :person_gone, state)
      nil -> skip_and_go_on(id, campaign_id, :no_email, state)
      email -> deliver(delivery, email)
    end
  end

  # One left sending by a run that stopped is failed rather than skipped: it may not be skipped.
  defp skip_and_go_on(id, campaign_id, reason, state) do
    if state == :sending,
      do: fail(id, campaign_id, Atom.to_string(reason)),
      else: skip(id, campaign_id, reason)

    {:cont, :ok}
  end

  defp deliver(delivery, email) do
    %{delivery_id: id, campaign_id: campaign_id} = delivery
    campaign = ReadModels.get(Tables.campaigns(), campaign_id)

    if delivery.state == :queued,
      do:
        record(
          %E.HandedOver{delivery_id: id, campaign_id: campaign_id},
          :mailer,
          "sending:" <> id
        )

    message = Message.build(campaign, id, config(:links))
    take_off(id)

    case config(:mailer).deliver([to: [{:address, email}]] ++ message) do
      {:ok, [%{sent?: true} = result]} ->
        record(
          %E.Relayed{
            delivery_id: id,
            campaign_id: campaign_id,
            message_id: result.message_id
          },
          :mailer,
          "sent:" <> id
        )

        landed(id)
        {:cont, :ok}

      {:ok, [_refused]} ->
        fail(id, campaign_id, "refused")
        landed(id)
        {:cont, :ok}

      {:error, reason} when reason in @stop ->
        Logger.warning("campaigns stopped sending: #{reason}")
        landed(id)
        {:halt, :ok}

      {:error, reason} ->
        fail(id, campaign_id, kind(reason))
        landed(id)
        {:cont, :ok}
    end
  end

  # A call begun: until its outcome is recorded, a run that finds it here does not call again.
  defp take_off(id) do
    ReadModels.repo().insert_all(
      "campaign_sends_in_flight",
      [%{delivery_id: id, started_at: DateTime.utc_now()}],
      on_conflict: :nothing
    )
  end

  defp landed(id),
    do:
      ReadModels.repo().delete_all(
        from(f in "campaign_sends_in_flight", where: f.delivery_id == ^id)
      )

  # A call begun minutes ago is another run's, on another node, still on its way; one begun longer
  # ago than a run lasts was cut off.
  defp in_flight(id) do
    case ReadModels.repo().one(
           from(f in "campaign_sends_in_flight",
             where: f.delivery_id == ^id,
             select: type(f.started_at, :utc_datetime_usec)
           )
         ) do
      nil ->
        nil

      at ->
        if DateTime.diff(DateTime.utc_now(), at) > @cut_off, do: :cut_off, else: :on_its_way
    end
  end

  defp in_flight?(id), do: in_flight(id) != nil

  defp finish do
    pending =
      from(d in "campaign_deliveries",
        where: d.state in ["queued", "sending"],
        distinct: true,
        select: d.campaign_id
      )

    from(c in "campaigns",
      where: c.status == "sending" and c.campaign_id not in subquery(pending),
      select: c.campaign_id
    )
    |> ReadModels.repo().all()
    |> Enum.each(fn id ->
      failed? =
        from(d in "campaign_deliveries", where: d.campaign_id == ^id and d.state == "failed")
        |> ReadModels.repo().exists?()

      if failed?,
        do: record(%E.SentWithErrors{campaign_id: id}, :mailer, "finish:" <> id),
        else: record(%E.Sent{campaign_id: id}, :mailer, "finish:" <> id)
    end)
  end

  defp skip(id, campaign_id, reason),
    do:
      record(
        %E.Skipped{delivery_id: id, campaign_id: campaign_id, reason: reason},
        :mailer,
        "skip:" <> id
      )

  defp fail(id, campaign_id, failure),
    do:
      record(
        %E.Failed{delivery_id: id, campaign_id: campaign_id, failure: failure},
        :mailer,
        "fail:" <> id
      )

  defp suppressed?(person),
    do:
      from(s in "campaign_suppressions", where: s.person_id == ^person)
      |> ReadModels.repo().exists?()

  # The person's primary email as the directory holds it now; `:gone` when they are not there.
  defp email(person) do
    case ReadModels.get(Crm.People.PeopleTable.table(), person) do
      nil -> :gone
      %{deleted_at: %DateTime{}} -> :gone
      row -> row.emails && Map.get(row.emails, :primary_email)
    end
  end

  @doc "The id of a person's delivery of a campaign."
  def delivery_id(campaign_id, person_id) do
    <<a::binary-8, b::binary-4, c::binary-4, d::binary-4, e::binary-12, _::binary>> =
      Base.encode16(:crypto.hash(:sha256, "delivery:#{campaign_id}:#{person_id}"), case: :lower)

    Enum.join([a, b, c, d, e], "-")
  end

  defp kind({kind, _reasons}) when is_atom(kind), do: Atom.to_string(kind)
  defp kind(kind) when is_atom(kind), do: Atom.to_string(kind)
  defp kind(_other), do: "failed"

  defp record(event, actor, key) do
    {:ok, _receipt} =
      EhOsContract.record(Crm.Contracts.Campaigns, event,
        actor: Actor.system(actor),
        idempotency_key: key
      )

    true
  end

  defp config(key), do: Application.fetch_env!(:crm, __MODULE__) |> Keyword.fetch!(key)
end
