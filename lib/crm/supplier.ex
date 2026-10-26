defmodule Crm.Supplier do
  @moduledoc """
  What a decision depends on that the caller does not get to say (`supplied_by: :host` in the
  contracts): whether a domain or an email is already another record's, and who the member is
  that connects an account or blocks a handle. It answers from the read models, which dispatch
  writes in the transaction of the command that changes them.
  """

  @behaviour EhOsContract.Supplier

  import Ecto.Query

  alias Crm.Companies.DomainName
  alias Crm.ReadModels

  @impl true
  def supply(_actor, %{name: name, given: given}) when name in [:add_company, :edit_company] do
    {:ok,
     %{domain_in_use: domain_in_use?(DomainName.of(given[:domain_name]), given[:company_id])}}
  end

  def supply(_actor, %{name: name, given: given}) when name in [:add_person, :edit_person] do
    email = Crm.People.PeopleTable.primary_email(given[:emails])
    {:ok, %{email_in_use: email_in_use?(email, given[:person_id])}}
  end

  def supply(%{subject: member}, %{name: :connect_account}), do: {:ok, %{owner_id: member}}

  def supply(%{subject: member}, %{name: :block_handle, given: given}) do
    handle = String.downcase(given.handle)

    blocked =
      from(r in "blocklist", where: r.owner_id == ^member and r.handle == ^handle)
      |> ReadModels.repo().exists?()

    {:ok, %{owner_id: member, already_blocked: blocked}}
  end

  defp email_in_use?(nil, _person_id), do: false

  defp email_in_use?(email, person_id) do
    from(r in "people", where: r.primary_email == ^email and not r.deleted)
    |> other_than(:person_id, person_id)
    |> ReadModels.repo().exists?()
  end

  defp domain_in_use?(nil, _company_id), do: false

  defp domain_in_use?(domain, company_id) do
    from(r in "companies", where: r.domain == ^domain and not r.deleted)
    |> other_than(:company_id, company_id)
    |> ReadModels.repo().exists?()
  end

  defp other_than(query, _key, nil), do: query
  defp other_than(query, key, id), do: where(query, [r], field(r, ^key) != ^id)
end
