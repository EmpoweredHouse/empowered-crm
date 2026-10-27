defmodule CrmWeb.WorkflowWebhookController do
  @moduledoc """
  A workflow's webhook: `POST /hooks/workflows/:id`, behind the `:commands` pipeline, so only a
  caller with a credential EHOS issued, holding `crm.trigger_workflow`, triggers it. The body is
  the run's payload, `{{trigger.payload.…}}` to its steps.
  """

  use CrmWeb, :controller

  alias CrmWeb.ContractCall

  @doc "Triggers the workflow with the request's body."
  def trigger(conn, %{"id" => id}) do
    actor = conn.assigns[:eh_os_contract_actor]
    payload = conn.body_params |> Map.drop(["id"]) |> Jason.encode!()

    case ContractCall.command(actor, "crm.trigger_workflow", %{workflow_id: id, payload: payload}) do
      {:ok, _receipt} -> conn |> put_status(202) |> json(%{triggered: id})
      {:error, message} -> conn |> put_status(422) |> json(%{refused: message})
    end
  end
end
