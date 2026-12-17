defmodule CrmWeb.RecordSubmission do
  @moduledoc """
  A record form's two commands. The browser can return an encrypted submission after
  reconnecting. Only the creation receipt supplies the identity for the link.
  """

  alias CrmWeb.{ContractCall, Endpoint, RecordCommand}
  alias CrmWeb.Live.Records

  @salt "record submission v1"
  @invalid "This submission is no longer valid."
  @type operation :: :task | :note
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

  @spec submit(map(), operation(), target(), String.t(), map() | :retry) ::
          {:ok, EhosContract.Receipt.t()}
          | {:error, String.t()}
          | {:error, {:unlinked, t(), String.t()}}
  def submit(session, operation, record, token, params) do
    with {:ok, actor} <- current_actor(session),
         {:ok, state} <- verify(token, actor.subject, operation, record),
         :ok <- authorize(actor, state),
         {:ok, created} <- create(session, state, params) do
      link(session, created)
    end
  end

  defp seal(state), do: Phoenix.Token.encrypt(Endpoint, @salt, state)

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

  defp authorize(actor, state) do
    if ContractCall.can?(actor, "crm.link_#{state.operation}") and
         (state.created_id != nil or ContractCall.can?(actor, "crm.create_#{state.operation}")),
       do: :ok,
       else: {:error, ContractCall.message("", :missing_capability)}
  end

  defp create(_session, %{created_id: id} = state, :retry) when is_binary(id), do: {:ok, state}

  defp create(session, %{operation: :task, created_id: nil} = state, %{"title" => title} = params)
       when is_binary(title) do
    with {:ok, deadline} <- CrmWeb.TaskForm.deadline(params, nil),
         input = Map.merge(deadline, %{title: Records.blank(title), assignee_id: state.subject}),
         {:ok, receipt} <-
           RecordCommand.current().command(session, "crm.create_task", input, state.create_key) do
      created = %{state | created_id: receipt.identity.task_id}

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

  defp create(session, %{operation: :note, created_id: nil} = state, %{
         "title" => title,
         "body" => body
       })
       when is_binary(title) and is_binary(body) do
    markdown = Records.blank(body)
    input = %{title: Records.blank(title), body: markdown && %{markdown: markdown}}

    with {:ok, receipt} <-
           RecordCommand.current().command(session, "crm.create_note", input, state.create_key) do
      {:ok, %{state | created_id: receipt.identity.note_id}}
    end
  end

  defp create(_, _, _), do: {:error, @invalid}

  defp link(session, state) do
    input = %{
      "#{state.record.kind}_id" => state.record.id,
      "#{state.operation}_id" => state.created_id
    }

    case RecordCommand.current().command(
           session,
           "crm.link_#{state.operation}",
           input,
           state.link_key
         ) do
      {:ok, _} = ok ->
        ok

      {:error, message} ->
        pending_link(state, message)
    end
  end

  defp pending_link(state, message) do
    pending = %{token: seal(state), created_id: state.created_id, recovered?: false}
    {:error, {:unlinked, pending, message}}
  end
end
