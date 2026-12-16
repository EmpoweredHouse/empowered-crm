defmodule Crm.Accounts.Sources do
  @moduledoc """
  One owner-sealed resource binding per channel and connection. The append
  lock serializes the empty-stream check with both recordings and disconnect.
  """
  alias Crm.Accounts.{Active, ConnectionHistory, Tokens}
  alias Crm.Contracts.Accounts
  alias Crm.Repo
  alias EhosContract.{Actor, Codec, Key, Model, Personal, Store}

  @channels [:mail, :calendar]

  @spec install(String.t(), String.t(), atom(), map(), boolean()) :: :ok | {:error, atom()}
  def install(id, owner, provider, sources, reauthorize?) do
    result =
      Active.locked(fn ->
        with {:ok, %{owner_id: ^owner, provider: ^provider}} <- Active.fetch(id),
             true <- Tokens.connected?(id) == reauthorize?,
             {:ok, [principal | _]} <- resource(provider, :mail, sources[:issuer], sources[:mail]),
             {:ok, [^principal, _]} <-
               resource(provider, :calendar, sources[:issuer], sources[:calendar]),
             h = ConnectionHistory.read(id),
             :ok <- bind(id, h, sources, reauthorize?),
             true <- Enum.all?(@channels, &matches?(id, h, sources, &1)) do
          {:ok, :bound}
        else
          _ -> {:error, :source_mismatch}
        end
      end)

    case result do
      {:ok, :bound} -> :ok
      error -> error
    end
  end

  defp bind(_, _, _, true), do: :ok

  defp bind(id, h, sources, false) do
    with false <- previously_imported?(id),
         true <- Enum.all?(@channels, &(read(id, h, &1) == :missing)),
         {:ok, %{duplicate: false}} <- record(id, h, sources, :mail),
         {:ok, %{duplicate: false}} <- record(id, h, sources, :calendar) do
      :ok
    end
  end

  # Lost credentials do not turn an already used connection into a
  # first-time, tokenless API account. A new proof cannot cover old imports.
  defp previously_imported?(id) do
    import Ecto.Query
    tag = Key.tag(:connected_account_id, id)

    Repo.exists?(
      from e in EhosContract.Event,
        where:
          e.type in ~w(crm.messages.email_imported crm.calendar.meeting_imported) and
            ^tag in e.tags
    )
  end

  defp matches?(id, h, sources, channel) do
    case read(id, h, channel) do
      %{issuer: issuer, resource_id: resource} ->
        issuer == sources.issuer and resource == sources[channel]

      _ ->
        false
    end
  end

  defp record(id, h, sources, channel) do
    {_, module, actor} = spec(channel)

    event =
      struct!(module,
        connected_account_id: id,
        owner_id: h.owner_id,
        provider: h.provider,
        issuer: sources.issuer,
        resource_id: sources[channel]
      )

    EhosContract.record(Accounts, event,
      actor: Actor.system(actor),
      idempotency_key: "source:#{channel}:#{id}"
    )
  end

  @spec read(String.t(), map(), atom()) :: map() | :missing | :invalid
  def read(id, h, channel) do
    {unit, _, actor} = spec(channel)
    stream = Key.stream(unit, [id])
    verify(Store.read_stream(Repo, stream, 0), id, h, channel, stream, actor, nil)
  end

  @spec positions(map(), atom()) :: map()
  def positions(histories, channel) do
    {unit, _, actor} = spec(channel)
    streams = Map.new(histories, fn {id, _} -> {Key.stream(unit, [id]), id} end)
    owners = Enum.uniq(for {_, h} <- histories, do: {:workspace_member, h.owner_id})
    keys = Personal.for_reading(Repo, owners)

    for {stream, events} <- Crm.Import.Streams.read(Map.keys(streams)),
        id = streams[stream],
        %{position: position} <- [verify(events, id, histories[id], channel, stream, actor, keys)],
        into: %{},
        do: {id, position}
  end

  defp verify(events, id, h, channel, stream, actor, keys) do
    type = "crm.accounts.#{channel}_source_verified"

    case events do
      [] ->
        :missing

      [
        %{
          contract: "crm.accounts",
          schema_version: 1,
          stream_version: 1,
          stream_id: ^stream,
          type: ^type
        } = event
      ] ->
        validate(event, id, h, actor, channel, keys)

      _ ->
        :invalid
    end
  end

  defp validate(event, id, h, actor, channel, keys) do
    with true <-
           event.actor == "system:#{actor}" and Key.tag(:connected_account_id, id) in event.tags,
         true <- event.metadata["idempotency_key"] == "source:#{channel}:#{id}",
         true <- Key.tag(:owner_id, h.owner_id) in event.tags,
         true <-
           event.position > h.opened_at and (is_nil(h.closed_at) or event.position < h.closed_at),
         true <-
           event.payload["connected_account_id"] == id and event.payload["owner_id"] == h.owner_id,
         true <- event.payload["provider"] == to_string(h.provider),
         keys = keys || Personal.for_reading(Repo, [{:workspace_member, h.owner_id}]),
         true <- map_size(keys) > 0,
         declaration = Enum.find(Model.fetch(Accounts).events, &(&1.type == event.type)),
         {:ok, fields} <-
           Codec.decode(declaration.fields, event.payload, Codec.values(Crm.Domain),
             open: Personal.opener(keys, event.type)
           ),
         {:ok, parts} <- resource(h.provider, channel, fields.issuer, fields.resource_id) do
      %{
        issuer: fields.issuer,
        resource_id: fields.resource_id,
        parts: parts,
        position: event.position
      }
    else
      _ -> :invalid
    end
  end

  defp resource(provider, channel, issuer, encoded) do
    with true <- valid_issuer?(provider, issuer) and is_binary(encoded),
         {:ok, parts} when is_list(parts) <- Jason.decode(encoded),
         true <- Enum.all?(parts, &present?/1),
         true <- valid_parts?(provider, channel, parts) do
      {:ok, parts}
    else
      _ -> :invalid
    end
  end

  defp valid_issuer?(:google, "https://accounts.google.com"), do: true

  defp valid_issuer?(:microsoft, "https://login.microsoftonline.com/" <> suffix) do
    case String.split(suffix, "/") do
      [tid, "v2.0"] -> match?({:ok, ^tid}, Ecto.UUID.cast(tid))
      _ -> false
    end
  end

  defp valid_issuer?(_, _), do: false

  defp valid_parts?(:google, :mail, [_]), do: true
  defp valid_parts?(:microsoft, :mail, [_, inbox, sent]), do: inbox != sent
  defp valid_parts?(_, :calendar, [_, _]), do: true
  defp valid_parts?(_, _, _), do: false

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
  defp spec(:mail), do: {:verified_mailbox, Accounts.Events.MailSourceVerified, :mail_sync}

  defp spec(:calendar),
    do: {:verified_calendar, Accounts.Events.CalendarSourceVerified, :calendar_sync}
end
