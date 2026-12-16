defmodule Crm.Companies.AccountContexts do
  @moduledoc """
  Transactional field revisions and sealed values. A company with no text needs no key.
  The primary key is also the erasure index.
  """
  use Crm.Contracts.Companies, read_model: :account_contexts
  require Logger
  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]
  alias EhosContract.Personal
  @table "account_contexts"
  @context "crm.companies.account_contexts"
  @revision %{
    set_account_brief: :brief_revision,
    set_account_rating: :rating_revision,
    clear_account_rating: :rating_revision,
    set_account_tags: :tags_revision
  }

  defp company(id), do: from(c in @table, where: c.company_id == ^id)

  defp active(id) do
    behind =
      from s in EhosContract.SubscriptionRecord,
        where:
          s.name == "crm.companies:read_model:account_contexts" and
            s.status in ^EhosContract.SubscriptionRecord.behind(),
        select: 1

    from c in company(id), where: c.active and not exists(subquery(behind))
  end

  @spec current?(atom(), map()) :: boolean()
  def current?(name, given) do
    column = Map.fetch!(@revision, name)

    case find(given.company_id) do
      nil -> false
      row -> Map.fetch!(row, column) == given.expected_revision
    end
  end

  @spec find(String.t()) :: Row.t() | nil
  def find(id) do
    query =
      from c in active(id),
        select:
          map(c, [
            :company_id,
            :brief,
            :tags,
            :rating,
            :brief_revision,
            :tags_revision,
            :rating_revision
          ])

    with %{} = row <- repo().one(query, log: false, telemetry_event: nil) do
      read(row, query)
    end
  end

  defp read(%{brief: nil, brief_revision: 0, tags: nil, tags_revision: 0} = row, _),
    do: struct!(Row, %{row | brief: "", tags: []})

  defp read(row, query) do
    subject = {:company_account_context, row.company_id}
    open = Personal.opener(Personal.for_reading(repo(), [subject]), @context)

    with ^row <- repo().one(query, log: false, telemetry_event: nil),
         {:ok, brief} <- unseal(open, subject, "brief", row.brief_revision, row.brief, ""),
         {:ok, tags} <- unseal(open, subject, "tags", row.tags_revision, row.tags, []) do
      struct!(Row, %{row | brief: brief, tags: tags})
    else
      _ -> nil
    end
  end

  defp unseal(_, _, _, 0, nil, default), do: {:ok, default}

  defp unseal(open, {_, id} = subject, field, revision, sealed, _) do
    case open.("#{field}.#{revision}", subject, sealed) do
      {:ok, _} = result ->
        result

      :error ->
        Logger.error("Unreadable account context company_id=#{id} field=#{field}")
        :error
    end
  end

  @impl true
  def added(event) do
    {1, _} = repo().insert_all(@table, [%{company_id: event.company_id}])
    :ok
  end

  @impl true
  def account_brief_changed(event), do: seal(event, :brief, :brief_revision, event.brief)
  @impl true
  def account_tags_changed(event), do: seal(event, :tags, :tags_revision, event.tags)

  defp seal(_, _, _, %EhosContract.Erased{}), do: :ok

  defp seal(%{company_id: id, subject_id: id}, field, column, value) do
    subject = {:company_account_context, id}
    revision = repo().one!(from c in company(id), select: field(c, ^column)) + 1
    prepared = Personal.prepare(repo(), [subject])
    {:ok, keys} = Personal.for_writing(repo(), prepared)
    sealed = Personal.sealer(keys, @context).("#{field}.#{revision}", subject, value)
    change_row(id, set: [{field, sealed}, {column, revision}])
  end

  @impl true
  def account_rated(event),
    do: change_row(event.company_id, set: [rating: event.rating], inc: [rating_revision: 1])

  @impl true
  def account_rating_cleared(event),
    do: change_row(event.company_id, set: [rating: nil], inc: [rating_revision: 1])

  @impl true
  def deleted(event), do: change_row(event.company_id, set: [active: false])
  @impl true
  def restored(event), do: change_row(event.company_id, set: [active: true])

  defp change_row(id, changes) do
    {1, _} = repo().update_all(company(id), changes, log: false, telemetry_event: nil)
    :ok
  end

  @impl true
  def destroyed(event), do: forget(:company_account_context, event.company_id)
  @impl true
  def forget(:company_account_context, id) do
    repo().delete_all(company(id))
    :ok
  end

  @impl true
  def reset do
    repo().delete_all(@table)
    :ok
  end
end

defmodule Crm.Companies.FindAccountContext do
  @moduledoc "The active company's current account fields."
  use Crm.Contracts.Companies, query: :find_account_context
  @impl true
  def find_account_context(%FindAccountContext{company_id: id}, _),
    do: Crm.Companies.AccountContexts.find(id)
end

defmodule Crm.Companies.EraseDestroyedAccountContext do
  @moduledoc "Destruction commits first. Durable subject erasure makes retries harmless."
  use Crm.Contracts.Companies, effect: :erase_destroyed_account_context
  @impl true
  def destroyed(%Destroyed{company_id: id}) do
    actor = EhosContract.Actor.reaction(:effect, :erase_destroyed_account_context)
    {:ok, _} = EhosContract.erase(:company_account_context, id, actor: actor)
    :ok
  end
end
