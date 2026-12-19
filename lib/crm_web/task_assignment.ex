defmodule CrmWeb.TaskAssignment do
  @moduledoc """
  Task detail assignments. Only self and clear have actions. The read-only recipient
  checks require a trusted source and reread the task on every attempt.
  """

  alias Crm.Tasks.Eligibility
  alias Crm.Tasks.Eligibility.Evidence
  alias CrmWeb.{ContractCall, Endpoint}

  @salt "task assignment v1"

  @spec token(EhosContract.Actor.t(), String.t(), String.t()) :: String.t()
  def token(actor, id, choice) when choice in ["me", "nobody"] do
    Phoenix.Token.encrypt(Endpoint, @salt, {actor.subject, id, choice, Ecto.UUID.generate()})
  end

  @doc "Recover the original choice without issuing an assignment."
  @spec recover(EhosContract.Actor.t(), String.t(), term()) :: map() | nil
  def recover(%{subject: subject}, id, token) when is_binary(token) and token != "" do
    case Phoenix.Token.decrypt(Endpoint, @salt, token, max_age: 86_400) do
      {:ok, {^subject, ^id, choice, key}} when choice in ["me", "nobody"] ->
        %{choice: choice, key: key}

      _ ->
        nil
    end
  end

  def recover(_, _, _), do: nil

  @spec submit(ContractCall.as(), String.t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def submit(as, id, %{"to" => choice, "submission" => token})
      when choice in ["me", "nobody"] and is_binary(token) do
    with {:ok, actor} <- ContractCall.actor(as),
         %{choice: ^choice, key: key} <- recover(actor, id, token) do
      input = %{task_id: id, assignee_id: assignee(choice, actor.subject)}
      assign_task(actor, input, key)
    else
      {:error, reason} when reason in [:signed_out, :ehos_unavailable, :renewal_busy] ->
        {:error, ContractCall.message("crm.assign_task", reason)}

      _ ->
        unavailable()
    end
  end

  def submit(_, _, _), do: unavailable()

  defp assignee("me", subject), do: subject
  defp assignee("nobody", _), do: nil

  defp unavailable, do: {:error, "Choose an available assignment on this task."}

  defp assign_task(actor, input, key) do
    case ContractCall.command(actor, "crm.assign_task", input, key) do
      {:ok, %{duplicate: true}} -> {:ok, "Earlier assignment confirmed."}
      {:ok, _} -> {:ok, "Assignee changed"}
      {:error, message} -> {:error, message}
    end
  end

  @spec candidates(ContractCall.as(), String.t(), Eligibility.source(), [String.t()], [
          Evidence.target()
        ]) ::
          {:ok, [String.t()]} | :unverifiable
  def candidates(as, id, source, subjects, intended) do
    with {:ok, links} <- links(as, id, intended) do
      Eligibility.candidates(source, subjects, links)
    end
  end

  @spec check(ContractCall.as(), String.t(), Eligibility.source(), String.t(), [Evidence.target()]) ::
          Eligibility.decision()
  def check(as, id, source, subject, intended) do
    with {:ok, links} <- links(as, id, intended) do
      Eligibility.check(source, subject, links)
    end
  end

  defp links(as, id, intended) do
    case ContractCall.row(as, "crm.find_task", %{task_id: id}) do
      %{deleted_at: nil, company_ids: companies, person_ids: people, opportunity_ids: deals}
      when is_list(companies) and is_list(people) and is_list(deals) and is_list(intended) ->
        current =
          for {kind, ids} <- [company: companies, person: people, opportunity: deals],
              target <- ids,
              do: %{kind: kind, id: target}

        {:ok, current ++ intended}

      _ ->
        :unverifiable
    end
  end
end
