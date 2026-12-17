defmodule CrmWeb.ApiCase do
  @moduledoc """
  A test that reaches the contracts the way a caller does: through `/api`, with a credential
  EHOS would issue (`EhosContract.Auth.Testing`). Every append to the engine's log takes one lock,
  held for the sandbox's whole transaction, so such a test is `async: false`.
  """

  use ExUnit.CaseTemplate

  import Phoenix.ConnTest
  import Plug.Conn

  @endpoint CrmWeb.Endpoint

  @contracts [
    Crm.Contracts.OpportunityViews,
    Crm.Contracts.Bookings,
    Crm.Contracts.Industries,
    Crm.Contracts.ReportingCurrency,
    Crm.Contracts.OrganizationMetrics,
    Crm.Contracts.CustomFields,
    Crm.Contracts.WorkspaceDirectoryViews,
    Crm.Contracts.Companies,
    Crm.Contracts.People,
    Crm.Contracts.Opportunities,
    Crm.Contracts.Notes,
    Crm.Contracts.Tasks,
    Crm.Contracts.Timeline,
    Crm.Contracts.Accounts,
    Crm.Contracts.Messages,
    Crm.Contracts.Calendar,
    Crm.Contracts.Attachments,
    Crm.Contracts.Dashboards,
    Crm.Contracts.Campaigns,
    Crm.Contracts.Workflows
  ]

  using do
    quote do
      use CrmWeb.ConnCase, async: false
      use EhosContract.Auth.Testing

      import CrmWeb.ApiCase
    end
  end

  @doc "The contracts `/api` serves."
  def contracts, do: @contracts

  @doc "A credential for the member `subject` that holds every capability of a member."
  def member(subject) do
    capabilities =
      @contracts
      |> Enum.flat_map(&Map.keys(EhosContract.Model.capabilities(&1)))

    EhosContract.Auth.Testing.credential(subject, capabilities)
  end

  @doc """
  Sends the command `capability` with `params`, as JSON, and answers the response. `/api` refuses a
  command whose body is not `application/json` with 415.
  """
  def command(token, capability, params, idempotency_key \\ nil) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> then(
      &if idempotency_key, do: put_req_header(&1, "idempotency-key", idempotency_key), else: &1
    )
    |> post("/api/commands/#{capability}", Jason.encode!(params))
  end

  @doc "Sends a command that creates its unit, and answers the identity the library gave it."
  def create(token, capability, params, identity) do
    conn = command(token, capability, params, Ecto.UUID.generate())
    assert %{"identity" => %{^identity => id}} = json_response(conn, 200)
    id
  end

  @doc "Asks the query `capability` with `params`, and answers the response."
  def query(token, capability, params) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("/api/queries/#{capability}", params)
  end

  @doc "Asserts the command was accepted."
  def accepted(conn), do: assert(conn.status == 200, conn.resp_body)

  @doc "The rows a query answered."
  def rows(conn), do: json_response(conn, 200)["rows"]

  @doc "The row a query answered."
  def row(conn), do: json_response(conn, 200)["row"]
end
