defmodule CrmWeb.LiveCase do
  @moduledoc """
  A test of the CRM's pages, as a person signed in through EHOS would use them: the browser's
  session names a person whose credential `EhOsContract.Auth.Testing.sign_in/3` issued, with the
  capabilities the test gives. The pages dispatch through the engine, so such a test is
  `async: false`, as an API test is.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      use CrmWeb.ConnCase, async: false
      use EhOsContract.Auth.Testing

      import Phoenix.LiveViewTest
      import CrmWeb.LiveCase
    end
  end

  @doc "Every capability a member holds: those the contracts `/api` serves declare."
  def member_capabilities do
    Enum.flat_map(CrmWeb.ApiCase.contracts(), &Map.keys(EhOsContract.Model.capabilities(&1)))
  end

  @doc "`conn`, signed in as `subject` holding `capabilities` (every member's by default)."
  def signed_in(conn, subject \\ "member-tim", capabilities \\ member_capabilities()) do
    token = EhOsContract.Auth.Testing.sign_in(subject, capabilities)
    Plug.Test.init_test_session(conn, %{EhOsContract.Auth.Session.session_key() => token})
  end

  @doc "Every member capability but those named."
  def without(capabilities), do: member_capabilities() -- capabilities

  @doc "Sends a command as the member `member-tim`, outside the pages; answers `identity` of it."
  def given(capability, input, identity \\ nil),
    do: given_as("member-tim", capability, input, identity)

  @doc "Sends a command as `subject`, outside the pages; answers `identity` of what it created."
  def given_as(subject, capability, input, identity \\ nil) do
    actor = EhOsContract.Actor.credential(subject, member_capabilities())
    {:ok, receipt} = CrmWeb.ContractCall.command(actor, capability, input)
    if identity, do: Map.fetch!(receipt.identity, identity), else: receipt
  end
end
