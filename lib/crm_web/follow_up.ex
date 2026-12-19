defmodule CrmWeb.FollowUp do
  @moduledoc """
  An explicit dated task for one active opportunity. Only the current member
  can supply their own read evidence. Other recipients require a trusted source.
  """
  alias Crm.Tasks.Eligibility
  alias CrmWeb.{ContractCall, TaskAssignment, TaskForm}
  alias CrmWeb.Live.Records

  @behaviour Eligibility.Evidence
  @reads ~w(crm.find_opportunity crm.find_task crm.tasks_of_record)
  @unavailable "Check access to the opportunity, task and assignee before retrying."

  @type source :: :self | Eligibility.source()
  @type actor :: EhosContract.Actor.t()
  @spec visible?(actor()) :: boolean()
  def visible?(actor), do: Enum.all?(@reads, &ContractCall.can?(actor, &1))

  @spec active?(actor(), String.t()) :: boolean()
  def active?(actor, id) do
    visible?(actor) and
      match?(
        %{opportunity_id: ^id, deleted_at: nil},
        ContractCall.row(actor, "crm.find_opportunity", %{opportunity_id: id})
      )
  end

  @spec tasks(actor(), String.t()) :: {:ok, list()} | {:error, String.t()}
  def tasks(actor, id) do
    with {:ok, rows} <- ContractCall.query(actor, "crm.tasks_of_record", %{record_id: id}) do
      {:ok, Enum.filter(rows, &(id in &1.opportunity_ids))}
    end
  end

  @spec prepare(actor(), Eligibility.Evidence.target(), map(), source()) ::
          {:ok, map()} | {:error, String.t()}
  def prepare(actor, %{kind: :opportunity, id: id} = target, params, source) do
    with %{"assignee" => choice, "title" => title} when is_binary(title) <- params,
         subject when is_binary(subject) <- recipient(actor, choice, source),
         {:ok, %{due_at: due} = deadline} when not is_nil(due) <- TaskForm.deadline(params, nil),
         true <- active?(actor, id),
         :eligible <- check(actor, source, &Eligibility.check(&1, subject, [target])) do
      {:ok, Map.merge(deadline, %{title: Records.blank(title), assignee_id: subject})}
    else
      {:error, _} = error -> error
      failure when failure in [false, :ineligible, :unverifiable] -> {:error, @unavailable}
      _ -> {:error, "Choose an assignee and a deadline."}
    end
  end

  defp recipient(actor, "me", :self), do: actor.subject
  defp recipient(_, subject, {_, _}), do: subject
  defp recipient(_, _, _), do: nil

  @spec before_link(actor(), map(), source()) :: :ok | {:error, String.t()}
  def before_link(actor, %{record: target, created_id: id, assignee: subject}, source) do
    with true <- active?(actor, target.id),
         %{deleted_at: nil, assignee_id: ^subject, due_at: due} when not is_nil(due) <-
           ContractCall.row(actor, "crm.find_task", %{task_id: id}),
         :eligible <-
           check(actor, source, &TaskAssignment.check(actor, id, &1, subject, [target])) do
      :ok
    else
      _ -> {:error, @unavailable}
    end
  end

  # The evidence interface takes a module, so scope the verified actor to this
  # synchronous check. Never reconstruct a credential from a recipient ID.
  defp check(actor, :self, fun) do
    previous = Process.put(__MODULE__, actor)

    try do
      fun.({"current", __MODULE__})
    after
      if previous, do: Process.put(__MODULE__, previous), else: Process.delete(__MODULE__)
    end
  end

  defp check(_, source, fun), do: fun.(source)

  @impl true
  def fetch("current", subject, targets) do
    case Process.get(__MODULE__) do
      %{subject: ^subject} = actor ->
        %{
          environment: "current",
          subject: subject,
          crm: true,
          reads: Map.new(targets, &{&1, readable?(actor, &1)})
        }

      _ ->
        :unverifiable
    end
  end

  defp readable?(actor, %{kind: :opportunity, id: id}), do: active?(actor, id)

  defp readable?(actor, %{kind: :company, id: id}),
    do: match?(%{deleted_at: nil}, ContractCall.row(actor, "crm.find_company", %{company_id: id}))

  defp readable?(actor, %{kind: :person, id: id}),
    do: match?(%{deleted_at: nil}, ContractCall.row(actor, "crm.find_person", %{person_id: id}))
end
