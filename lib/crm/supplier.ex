defmodule Crm.Supplier do
  @moduledoc """
  What a decision depends on that the caller does not get to say (`supplied_by: :host` in the
  contracts): whether a domain or an email is already another record's, who the member is that
  connects an account or blocks a handle, and what a stored file is. It answers from the read
  models, which dispatch writes in the transaction of the command that changes them.
  """

  @behaviour EhOsContract.Supplier

  import Ecto.Query

  alias Crm.Attachments.FileStore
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

  # What the command says of the file it claims is the stored file's, never the caller's.
  def supply(_actor, %{name: :attach_file, given: given}) do
    case FileStore.info(given[:file_id]) do
      nil ->
        {:ok, %{size: 0, sha256: nil, file_stored: false}}

      %{size: size, sha256: sha256} ->
        {:ok, %{size: size, sha256: sha256, file_stored: not FileStore.claimed?(given.file_id)}}
    end
  end

  def supply(%{subject: member}, %{name: :connect_account}), do: {:ok, %{owner_id: member}}

  def supply(%{subject: member}, %{name: :block_handle, given: given}) do
    handle = String.downcase(given.handle)

    blocked =
      from(r in "blocklist", where: r.owner_id == ^member and r.handle == ^handle)
      |> ReadModels.repo().exists?()

    {:ok, %{owner_id: member, already_blocked: blocked}}
  end

  @doc "Whether an active person other than `person_id` has `email` as primary email."
  @spec email_in_use?(String.t() | nil, String.t() | nil) :: boolean()
  def email_in_use?(nil, _person_id), do: false

  def email_in_use?(email, person_id) do
    from(r in "people", where: r.primary_email == ^email and not r.deleted)
    |> other_than(:person_id, person_id)
    |> ReadModels.repo().exists?()
  end

  @doc "Whether an active company other than `company_id` has the domain `domain`."
  @spec domain_in_use?(String.t() | nil, String.t() | nil) :: boolean()
  def domain_in_use?(nil, _company_id), do: false

  def domain_in_use?(domain, company_id) do
    from(r in "companies", where: r.domain == ^domain and not r.deleted)
    |> other_than(:company_id, company_id)
    |> ReadModels.repo().exists?()
  end

  defp other_than(query, _key, nil), do: query
  defp other_than(query, key, id), do: where(query, [r], field(r, ^key) != ^id)
end
