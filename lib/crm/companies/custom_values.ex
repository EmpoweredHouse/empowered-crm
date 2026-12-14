defmodule Crm.Companies.CustomValues do
  @moduledoc "Transactional company custom value current projection."
  use Crm.Contracts.Companies, read_model: :company_custom_values
  alias Crm.CustomValues.Store
  @table "company_custom_values"
  @impl true
  def added(e), do: Store.start(@table, e.company_id)
  @impl true
  def deleted(e), do: Store.delete(@table, e.company_id, :company)
  @impl true
  def restored(e), do: Store.restore(@table, e.company_id, :company)
  @impl true
  def destroyed(e), do: Store.forget(@table, e.company_id)
  @impl true
  def custom_value_set(e), do: Store.set(@table, e.company_id, :company_custom_values, e)
  @impl true
  def custom_value_cleared(e), do: Store.clear(@table, e.company_id, :company_custom_values, e)
  @impl true
  def forget(:company_custom_values, id), do: Store.forget(@table, id)
  @impl true
  def reset, do: Store.reset(@table)
end

defmodule Crm.Companies.ListCompanyCustomValues do
  @moduledoc "Authorized company custom value current."
  use Crm.Contracts.Companies, query: :list_company_custom_values
  @impl true
  def list_company_custom_values(params, %{actor: actor}),
    do: Crm.CustomValues.Store.read(:company, :current, params, actor, Row)
end

defmodule Crm.Companies.CustomValueChanges do
  @moduledoc "Transactional company custom value history projection."
  use Crm.Contracts.Companies, read_model: :company_custom_value_changes
  alias Crm.CustomValues.Store
  @table "company_custom_value_changes"
  @impl true
  def added(e), do: Store.start(@table, e.company_id)
  @impl true
  def deleted(e), do: Store.delete(@table, e.company_id, :company)
  @impl true
  def restored(e), do: Store.restore(@table, e.company_id, :company)
  @impl true
  def destroyed(e), do: Store.forget(@table, e.company_id)
  @impl true
  def custom_value_set(e), do: Store.set(@table, e.company_id, :company_custom_values, e)
  @impl true
  def custom_value_cleared(e), do: Store.clear(@table, e.company_id, :company_custom_values, e)
  @impl true
  def forget(:company_custom_values, id), do: Store.forget(@table, id)
  @impl true
  def reset, do: Store.reset(@table)
end

defmodule Crm.Companies.CompanyCustomValueHistory do
  @moduledoc "Authorized company custom value history."
  use Crm.Contracts.Companies, query: :company_custom_value_history
  @impl true
  def company_custom_value_history(params, %{actor: actor}),
    do: Crm.CustomValues.Store.read(:company, :history, params, actor, Row)
end

defmodule Crm.Companies.EraseCustomValues do
  @moduledoc "Durably erase the destroyed company's custom values."
  use Crm.Contracts.Companies, effect: :erase_destroyed_company_custom_values
  @impl true
  def destroyed(e) do
    actor = EhosContract.Actor.reaction(:effect, :erase_destroyed_company_custom_values)
    {:ok, _} = EhosContract.erase(:company_custom_values, e.company_id, actor: actor)
    :ok
  end
end
