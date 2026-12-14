defmodule Crm.People.CustomValues do
  @moduledoc "Transactional person custom value current projection."
  use Crm.Contracts.People, read_model: :person_custom_values
  alias Crm.CustomValues.Store
  @table "person_custom_values"
  @impl true
  def added(e), do: Store.start(@table, e.person_id)
  @impl true
  def deleted(e), do: Store.delete(@table, e.person_id, :person)
  @impl true
  def restored(e), do: Store.restore(@table, e.person_id, :person)
  @impl true
  def destroyed(e), do: Store.forget(@table, e.person_id)
  @impl true
  def custom_value_set(e), do: Store.set(@table, e.person_id, :person, e)
  @impl true
  def custom_value_cleared(e), do: Store.clear(@table, e.person_id, :person, e)
  @impl true
  def forget(:person, id), do: Store.forget(@table, id)
  @impl true
  def reset, do: Store.reset(@table)
end

defmodule Crm.People.ListPersonCustomValues do
  @moduledoc "Authorized person custom value current."
  use Crm.Contracts.People, query: :list_person_custom_values
  @impl true
  def list_person_custom_values(params, %{actor: actor}),
    do: Crm.CustomValues.Store.read(:person, :current, params, actor, Row)
end

defmodule Crm.People.CustomValueChanges do
  @moduledoc "Transactional person custom value history projection."
  use Crm.Contracts.People, read_model: :person_custom_value_changes
  alias Crm.CustomValues.Store
  @table "person_custom_value_changes"
  @impl true
  def added(e), do: Store.start(@table, e.person_id)
  @impl true
  def deleted(e), do: Store.delete(@table, e.person_id, :person)
  @impl true
  def restored(e), do: Store.restore(@table, e.person_id, :person)
  @impl true
  def destroyed(e), do: Store.forget(@table, e.person_id)
  @impl true
  def custom_value_set(e), do: Store.set(@table, e.person_id, :person, e)
  @impl true
  def custom_value_cleared(e), do: Store.clear(@table, e.person_id, :person, e)
  @impl true
  def forget(:person, id), do: Store.forget(@table, id)
  @impl true
  def reset, do: Store.reset(@table)
end

defmodule Crm.People.PersonCustomValueHistory do
  @moduledoc "Authorized person custom value history."
  use Crm.Contracts.People, query: :person_custom_value_history
  @impl true
  def person_custom_value_history(params, %{actor: actor}),
    do: Crm.CustomValues.Store.read(:person, :history, params, actor, Row)
end
