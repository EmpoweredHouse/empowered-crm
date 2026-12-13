defmodule Crm.Accounts.ConnectionHistory do
  @moduledoc """
  Validates one complete Accounts stream without opening the member's handle.
  A malformed channel stays unavailable until a complete replacement. Broken
  identity, authority or ordering invalidates the entire connection.
  """

  alias Crm.Contracts.Accounts
  alias EhosContract.{Codec, Key, Model, Store}

  # These are the v1 opening terms even if new accounts later start differently.
  @mail %{
    mail_visibility: :share_everything,
    mail_contact_policy: :sent,
    exclude_non_professional_emails: true,
    exclude_group_emails: true
  }
  @calendar %{
    calendar_visibility: :share_everything,
    calendar_contact_policy: :as_participant_and_organizer,
    exclude_private_events: false
  }

  @spec read(String.t()) :: map() | nil
  def read(id), do: fold(id, Store.read_stream(Crm.Repo, Key.stream(:connected_account, [id]), 0))

  @spec read_many([String.t()]) :: map()
  def read_many(ids) do
    keys = Map.new(ids, &{Key.stream(:connected_account, [&1]), &1})

    for {key, events} <- Crm.Import.Streams.read(Map.keys(keys)),
        id = Map.fetch!(keys, key),
        %{} = history <- [fold(id, events)],
        into: %{},
        do: {id, history}
  end

  @spec fold(String.t(), list()) :: map() | nil
  def fold(id, events) do
    key = Key.stream(:connected_account, [id])

    events
    |> Enum.reduce_while({nil, 0, 0}, fn event, {state, version, position} ->
      with %{
             stream_id: ^key,
             contract: "crm.accounts",
             schema_version: 1,
             payload: %{"connected_account_id" => ^id},
             stream_version: v,
             position: p
           } <- event,
           true <- v === version + 1 and is_integer(p) and p > position,
           %{} = next <- apply_event(state, event) do
        {:cont, {next, v, p}}
      else
        _ -> {:halt, {nil, 0, 0}}
      end
    end)
    |> elem(0)
  end

  defp apply_event(nil, %{type: "crm.accounts.connected", payload: payload} = event) do
    with %{"$eh" => "enc1", "k" => k, "d" => d} when is_integer(k) and k > 0 and is_binary(d) <-
           payload["handle"],
         {:ok, bytes} when byte_size(bytes) > 28 <- Base.decode64(d),
         {:ok, %{owner_id: owner, provider: provider}} <- decode(event),
         true <- String.trim(owner) != "" and event.actor == "actor:" <> owner do
      %{
        owner_id: owner,
        provider: provider,
        opened_at: event.position,
        closed_at: nil,
        mail: @mail,
        calendar: @calendar
      }
    else
      _ -> nil
    end
  end

  defp apply_event(%{closed_at: nil, owner_id: owner} = state, event) do
    if event.actor == "actor:" <> owner, do: change(state, event.type, event)
  end

  defp apply_event(_, _), do: nil

  defp change(state, "crm.accounts.disconnected", event), do: %{state | closed_at: event.position}

  defp change(state, "crm.accounts.mail_settings_changed", event),
    do: %{state | mail: mail(decode(event))}

  defp change(state, "crm.accounts.calendar_settings_changed", event),
    do: %{state | calendar: calendar(decode(event))}

  defp change(_, _, _), do: nil

  defp mail({:ok, fields}) when fields.visibility in [:share_everything, :metadata, :subject] do
    %{
      mail_visibility: fields.visibility,
      mail_contact_policy: fields.contact_policy,
      exclude_non_professional_emails: fields.exclude_non_professional_emails,
      exclude_group_emails: fields.exclude_group_emails
    }
  end

  defp mail(_), do: nil

  defp calendar({:ok, fields}) when fields.visibility in [:share_everything, :metadata] do
    %{
      calendar_visibility: fields.visibility,
      calendar_contact_policy: fields.contact_policy,
      exclude_private_events: fields.exclude_private_events
    }
  end

  defp calendar(_), do: nil

  defp decode(event) do
    declaration = Enum.find(Model.fetch(Accounts).events, &(&1.type == event.type))
    fields = Enum.reject(declaration.fields, &(&1.name == :handle))
    Codec.decode(fields, event.payload, Codec.values(Crm.Domain))
  end
end
