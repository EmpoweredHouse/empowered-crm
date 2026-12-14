defmodule Crm.Repo do
  use Ecto.Repo,
    otp_app: :crm,
    adapter: Ecto.Adapters.Postgres

  # The event store uses insert_all with RETURNING. Even an unencrypted numeric
  # rating would otherwise appear in SQL bind logs and query telemetry.
  defoverridable insert_all: 3

  @private_events ~w(crm.companies.custom_value_set crm.companies.custom_value_cleared crm.people.custom_value_set crm.people.custom_value_cleared crm.opportunities.custom_value_set crm.opportunities.custom_value_cleared crm.organization_metrics.definition_created crm.organization_metrics.draft_revised crm.organization_metrics.manual_version_activated crm.organization_metrics.enablement_changed crm.organization_metrics.version_restored crm.custom_fields.defined crm.custom_fields.revised crm.custom_fields.archived crm.companies.account_brief_changed crm.companies.account_tags_changed crm.companies.account_rated crm.companies.account_rating_cleared)
  def insert_all(EhosContract.Event, entries, opts) when is_list(entries) do
    options =
      if Enum.any?(entries, &match?(%{type: type} when type in @private_events, &1)),
        do: Keyword.merge(opts, log: false, telemetry_event: nil),
        else: opts

    super(EhosContract.Event, entries, options)
  end

  def insert_all(source, entries, opts), do: super(source, entries, opts)
end
