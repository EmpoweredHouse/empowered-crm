defmodule CrmWeb.ContractCall do
  @moduledoc """
  The one way a page calls a command or asks a query: `EhosContract.call/3`, as the signed-in
  person, so the engine asks EHOS's grant exactly as it does for a call through `/api`.

  The person is read again from the browser's session on every call
  (`EhosContract.Auth.Session.actor/1`), which renews a credential about to expire: a page lives
  longer than one. A refusal comes back as words a person reads: a rule's label, as the contract
  declares it, or why the call could not be made. No value of the call is in them, since a
  rejection carries none.
  """

  @behaviour CrmWeb.RecordCommand

  alias EhosContract.Actor
  alias EhosContract.Auth.Session

  @typedoc "Whom a page acts as: the LiveView's socket, its session map, a conn, or an actor."
  @type as :: Phoenix.LiveView.Socket.t() | map() | Plug.Conn.t() | Actor.t()

  @doc "Sends the command `name` (`crm.<command>`) with `input`, as `as`."
  @spec command(as(), String.t(), map()) :: {:ok, EhosContract.Receipt.t()} | {:error, String.t()}
  def command(as, name, input), do: command(as, name, input, Ecto.UUID.generate())

  @impl true
  @doc "Sends one submission. Keep its key for retries and issue a new one for the next submission."
  @spec command(as(), String.t(), map(), String.t()) ::
          {:ok, EhosContract.Receipt.t()} | {:error, String.t()}
  def command(_, _, %{amount: :invalid_money}, _), do: invalid_money()
  def command(_, _, %{annual_revenue: :invalid_money}, _), do: invalid_money()

  def command(as, name, input, key) do
    send_command(as, name, encode(input), key, [])
  end

  @doc "Decode form fields through EHOS with server-selected data and the original submission key."
  @spec form_command(as(), String.t(), map(), map(), String.t()) ::
          {:ok, EhosContract.Receipt.t()} | {:error, String.t()}
  def form_command(as, name, params, data, key) do
    send_command(as, name, params, key, form: true, data: data)
  end

  defp send_command(as, name, params, key, opts) do
    with {:ok, actor} <- actor(as),
         true <- is_binary(key),
         options = [actor: actor, idempotency_key: key] ++ opts,
         {:ok, receipt} <- EhosContract.call({:command, name}, params, options),
         true <-
           same_target?(receipt, name, Map.merge(params, encode(Keyword.get(opts, :data, %{})))) do
      {:ok, receipt}
    else
      false -> {:error, "This submission is no longer valid."}
      {:error, reason} -> {:error, message(name, reason)}
    end
  end

  defp invalid_money,
    do:
      {:error,
       "Enter an amount with up to six decimal places and a three-letter currency, or leave both blank."}

  # EHOS checks the actor and command but returns the first receipt regardless of new fields.
  defp same_target?(receipt, "crm.change_task_status", params),
    do: Crm.Tasks.StatusHistory.matches?(receipt, params)

  defp same_target?(%{duplicate: false}, _name, _params), do: true

  @qualifications Crm.Companies.Qualifications.writes()
  defp same_target?(receipt, name, params) when name in @qualifications,
    do: Crm.Companies.Qualifications.matches?(receipt.command_id, name, params)

  @booking_writes Crm.Bookings.writes()
  defp same_target?(receipt, name, params) when name in @booking_writes,
    do: Crm.Bookings.matches?(receipt.command_id, name, params)

  defp same_target?(receipt, name, params) do
    Enum.all?(receipt.identity, fn {field, id} -> Map.get(params, to_string(field), id) == id end) and
      same_record?(name, receipt.events, params)
  end

  defp same_record?("crm.set_reporting_currency", [event], params),
    do:
      event.revision == params["expected_revision"] + 1 and
        event.currency_code == params["currency_code"]

  defp same_record?(name, events, params)
       when name in ~w(crm.link_task crm.unlink_task crm.link_note crm.unlink_note) do
    fields = ~w(company_id person_id opportunity_id)

    case events do
      [event] -> Map.take(encode(event), fields) == Map.take(params, fields)
      _ -> false
    end
  end

  defp same_record?(name, [event], params)
       when name in ~w(crm.publish_workspace_view crm.revise_workspace_view crm.withdraw_workspace_view) do
    event.revision == Map.get(params, "expected_revision", 0) + 1 and
      to_string(event.kind) == Map.get(params, "kind", to_string(event.kind)) and
      Map.get(event, :definition) == params["definition"]
  end

  defp same_record?(name, [event], params)
       when name in ~w(crm.define_custom_field crm.revise_custom_field crm.archive_custom_field) do
    data = encode(event)

    event.version == Map.get(params, "expected_version", 0) + 1 and
      Enum.all?(Map.delete(params, "expected_version"), fn {k, v} -> data[k] == v end) and
      (name == "crm.archive_custom_field" or data["description"] == params["description"])
  end

  defp same_record?(name, [event], params)
       when name in ~w(crm.save_metric_formula crm.activate_metric_formula) do
    data = encode(event)

    event.revision == params["expected_revision"] + 1 and
      (name == "crm.save_metric_formula" or params["confirmed"] == true) and
      Enum.all?(Map.drop(params, ~w(expected_revision confirmed)), fn {k, v} -> data[k] == v end)
  end

  @values Crm.CustomValues.actions()
  defp same_record?(name, [event], params) when name in @values,
    do: Crm.CustomValues.matches?(event, params)

  defp same_record?(_name, _events, _params), do: true

  @doc "Asks the query `name` (`crm.<query>`) with `params`, as `as`."
  @spec query(as(), String.t(), map()) :: {:ok, term()} | {:error, String.t()}
  def query(as, name, params \\ %{}) do
    with {:ok, actor} <- actor(as),
         {:ok, answer} <- query_result(actor, name, params) do
      {:ok, answer}
    else
      {:error, reason} -> {:error, message(name, reason)}
    end
  end

  @doc "Asks as a verified actor, retaining the engine reason for a caller that handles refusals."
  @spec query_result(Actor.t(), String.t(), map()) :: {:ok, term()} | {:error, term()}
  def query_result(actor, name, params),
    do: EhosContract.call({:query, name}, encode(params), actor: actor)

  @doc "The rows `query/3` answers, or none when it is refused: a page shows what it may read."
  @spec rows(as(), String.t(), map()) :: [struct()]
  def rows(as, name, params \\ %{}) do
    case query(as, name, params) do
      {:ok, rows} when is_list(rows) -> rows
      _refused -> []
    end
  end

  @doc "The one row `query/3` answers, or nil when there is none or it is refused."
  @spec row(as(), String.t(), map()) :: struct() | nil
  def row(as, name, params) do
    case query(as, name, params) do
      {:ok, row} when not is_list(row) -> row
      _none -> nil
    end
  end

  @doc "Whether `actor` holds the capability `name`: a page hides what a person may not do."
  @spec can?(Actor.t() | nil, String.t()) :: boolean()
  def can?(%Actor{capabilities: held}, name), do: MapSet.member?(held, name)
  def can?(_nobody, _name), do: false

  @doc "The actor a page acts as, read from the browser's session."
  @spec actor(as()) :: {:ok, Actor.t()} | {:error, term()}
  def actor(%Actor{} = actor), do: {:ok, actor}
  def actor(%Phoenix.LiveView.Socket{assigns: %{session: session}}), do: Session.actor(session)
  def actor(%Plug.Conn{} = conn), do: Session.actor(conn)
  def actor(session) when is_map(session), do: Session.actor(session)

  @doc """
  `input` as JSON would carry it: string keys, enums and dates as text, a row's struct as its
  fields, nils left out.
  """
  @spec encode(term()) :: term()
  def encode(%DateTime{} = at), do: DateTime.to_iso8601(at)
  def encode(%Decimal{} = decimal), do: Decimal.to_string(decimal)

  def encode(%{__struct__: _} = struct),
    do: struct |> Map.from_struct() |> Map.drop([:__meta__]) |> encode()

  def encode(map) when is_map(map) do
    for {key, value} <- map, value != nil, into: %{}, do: {to_string(key), encode(value)}
  end

  def encode(list) when is_list(list), do: Enum.map(list, &encode/1)
  def encode(atom) when is_atom(atom) and atom not in [nil, true, false], do: Atom.to_string(atom)
  def encode(value), do: value

  @doc "Why the call `name` was refused, as a person reads it."
  @spec message(String.t(), term()) :: String.t()
  def message(name, %EhosContract.Rejection{invariant: rule}), do: rule_label(name, rule)

  def message(_name, {:invalid, _problems}),
    do: "Some of what you entered is not valid: check the fields and try again."

  def message(_name, reason) when reason in [:signed_out, :expired],
    do: "Your sign-in has ended. Sign in again."

  def message(_name, reason) when reason in [:ehos_unavailable, :renewal_busy],
    do: "EHOS cannot renew your sign-in right now. Try again shortly."

  def message(_name, :conflict), do: "Someone changed this at the same moment. Try again."
  def message(_name, :subject_erased), do: "This person's details were erased."
  def message(_name, :not_caught_up), do: "This is still being written. Try again shortly."

  def message(_name, reason) when reason in [:missing_capability, :outside_scope, :not_found],
    do: "Your roles do not let you do this."

  def message(_name, _reason), do: "This could not be done."

  # The label of the invariant or constraint `rule` that the command `name` was refused on.
  defp rule_label("crm." <> command, rule) do
    EhosContract.Registry.contracts()
    |> Enum.map(&EhosContract.Model.fetch/1)
    |> Enum.find_value(fn model ->
      case Enum.find(model.commands, &(Atom.to_string(&1.name) == command)) do
        nil -> nil
        command -> label(model, command, rule)
      end
    end)
    |> Kernel.||("This was refused: #{rule}.")
  end

  defp rule_label(_name, rule), do: "This was refused: #{rule}."

  defp label(model, command, rule) do
    rules =
      (Map.get(command, :constraints) || []) ++
        Enum.flat_map(model.units, &(Map.get(&1, :invariants) || []))

    case Enum.find(rules, &(&1.name == rule)) do
      %{label: label} -> label
      nil -> nil
    end
  end
end
