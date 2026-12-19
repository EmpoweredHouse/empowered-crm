defmodule CrmWeb.RecordSubmission do
  @moduledoc """
  A record form's two commands. The browser can return an encrypted submission after
  reconnecting. Only the creation receipt supplies the identity for the link.
  """

  alias CrmWeb.{ContractCall, Endpoint, FollowUp, RecordCommand}
  alias CrmWeb.Live.Records

  @salt "record submission v1"
  @invalid "This submission is no longer valid."
  @type operation :: :task | :note | :follow_up
  @type target :: %{kind: :company | :person | :opportunity, id: String.t()}
  @type t :: %{token: String.t(), created_id: String.t() | nil, recovered?: boolean()}

  @spec open(EhosContract.Actor.t(), operation(), target(), term()) :: t()
  def open(%{subject: subject}, operation, record, token \\ nil) do
    case verify(token, subject, operation, record) do
      {:ok, state} ->
        %{token: token, created_id: state.created_id, recovered?: true}

      {:error, _} ->
        state = %{
          subject: subject,
          operation: operation,
          record: record,
          create_key: Ecto.UUID.generate(),
          link_key: Ecto.UUID.generate(),
          created_id: nil
        }

        %{token: seal(state), created_id: nil, recovered?: false}
    end
  end

  @type result ::
          {:ok, EhosContract.Receipt.t()}
          | {:error, String.t() | :removed}
          | {:error, {:unlinked, t(), String.t()}}
  @spec submit(map(), operation(), target(), String.t(), map() | :retry) :: result()
  def submit(session, operation, record, token, params),
    do: submit(session, operation, record, token, params, :self)

  @doc "The eligibility source is supplied by the server, never by the form."
  @spec submit(
          map(),
          operation(),
          target(),
          String.t(),
          map() | :retry,
          :self | Crm.Tasks.Eligibility.source()
        ) :: result()
  def submit(session, operation, record, token, params, source) do
    with {:ok, actor} <- current_actor(session),
         {:ok, state} <- verify(token, actor.subject, operation, record),
         :ok <- authorize(actor, state),
         {:ok, created} <- create(session, state, params, actor, source) do
      link(session, created, source)
    end
  end

  defp seal(state), do: Phoenix.Token.encrypt(Endpoint, @salt, state)

  defp verify(token, _, _, _) when not is_binary(token), do: {:error, @invalid}

  defp verify(token, subject, operation, record) do
    case Phoenix.Token.decrypt(Endpoint, @salt, token) do
      {:ok, %{subject: ^subject, operation: ^operation, record: ^record}} = verified -> verified
      _ -> {:error, @invalid}
    end
  end

  defp current_actor(session) do
    case ContractCall.actor(session) do
      {:ok, _} = ok -> ok
      {:error, reason} -> {:error, ContractCall.message("", reason)}
    end
  end

  defp resource(:follow_up), do: :task
  defp resource(operation), do: operation

  defp authorize(actor, state) do
    if ContractCall.can?(actor, "crm.link_#{resource(state.operation)}") and
         (state.created_id != nil or
            ContractCall.can?(actor, "crm.create_#{resource(state.operation)}")),
       do: :ok,
       else: {:error, ContractCall.message("", :missing_capability)}
  end

  defp create(_session, %{created_id: id} = state, :retry, _, _) when is_binary(id),
    do: {:ok, state}

  defp create(
         _,
         %{operation: :follow_up, record: %{kind: :opportunity}, created_id: nil} = state,
         params,
         actor,
         source
       )
       when is_map(params) do
    with {:ok, input} <- FollowUp.prepare(actor, state.record, params, source) do
      create_task(actor, state, input)
    end
  end

  defp create(
         session,
         %{operation: :task, created_id: nil} = state,
         %{"title" => title} = params,
         _,
         _
       )
       when is_binary(title) do
    with {:ok, deadline} <- CrmWeb.TaskForm.deadline(params, nil) do
      create_task(
        session,
        state,
        Map.merge(deadline, %{title: Records.blank(title), assignee_id: state.subject})
      )
    end
  end

  defp create(
         session,
         %{operation: :note, created_id: nil} = state,
         %{
           "title" => title,
           "body" => body
         },
         _,
         _
       )
       when is_binary(title) and is_binary(body) do
    markdown = Records.blank(body)
    input = %{title: Records.blank(title), body: markdown && %{markdown: markdown}}

    with {:ok, receipt} <-
           RecordCommand.current().command(session, "crm.create_note", input, state.create_key) do
      {:ok, %{state | created_id: receipt.identity.note_id}}
    end
  end

  defp create(_, _, _, _, _), do: {:error, @invalid}

  defp create_task(as, state, input) do
    with {:ok, receipt} <-
           RecordCommand.current().command(as, "crm.create_task", input, state.create_key) do
      created = %{state | created_id: receipt.identity.task_id}
      created = retain_recipient(created, receipt)

      if CrmWeb.TaskForm.changed?(receipt, input) do
        pending_link(
          created,
          "The earlier task was created. Later changes were not saved. Retry only the link."
        )
      else
        {:ok, created}
      end
    end
  end

  defp retain_recipient(%{operation: :follow_up} = state, %{events: [event]}),
    do: Map.put(state, :assignee, event.assignee_id)

  defp retain_recipient(state, _), do: state

  defp link(session, %{operation: :follow_up} = state, source) do
    with {:ok, actor} when actor.subject == state.subject <- current_actor(session),
         :ok <- authorize(actor, state),
         :ok <- FollowUp.before_link(actor, state, source),
         {:ok, receipt} <- send_link(actor, state) do
      confirm_link(actor, state, receipt)
    else
      {:error, reason} -> pending_link(state, reason)
      _ -> pending_link(state, @invalid)
    end
  end

  defp link(session, state, _) do
    case send_link(session, state) do
      {:ok, _} = ok -> ok
      {:error, message} -> pending_link(state, message)
    end
  end

  defp confirm_link(actor, state, receipt) do
    case ContractCall.row(actor, "crm.find_task", %{task_id: state.created_id}) do
      %{deleted_at: nil, opportunity_ids: ids} ->
        if state.record.id in ids,
          do: {:ok, receipt},
          else: {:error, :removed}

      _ ->
        pending_link(state, "Could not confirm the current link.")
    end
  end

  defp send_link(session, state) do
    input = %{
      "#{state.record.kind}_id" => state.record.id,
      "#{resource(state.operation)}_id" => state.created_id
    }

    RecordCommand.current().command(
      session,
      "crm.link_#{resource(state.operation)}",
      input,
      state.link_key
    )
  end

  defp pending_link(state, message) do
    pending = %{token: seal(state), created_id: state.created_id, recovered?: false}
    {:error, {:unlinked, pending, message}}
  end
end
