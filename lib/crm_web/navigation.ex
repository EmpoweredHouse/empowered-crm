defmodule CrmWeb.Navigation do
  @moduledoc """
  The workspace destinations and the primary create action for each section.
  A direct visit can allow creation even when the member cannot list records.
  """

  use CrmWeb, :verified_routes

  alias CrmWeb.ContractCall

  @doc "The links a member can follow and the create grant for the mounted page."
  @spec for_view(EhosContract.Actor.t(), module()) :: %{links: [map()], can_create?: boolean()}
  def for_view(actor, view) do
    entries = destinations()

    links =
      for entry <- entries, link = destination(actor, entry), link != nil do
        Map.put(link, :active?, view in entry.views)
      end

    can_create? =
      Enum.any?(entries, fn entry ->
        view in entry.views and entry.create != nil and ContractCall.can?(actor, entry.create)
      end)

    %{links: links, can_create?: can_create?}
  end

  defp destination(actor, %{key: :tasks} = entry) do
    if Crm.Authorizer.task_page?(actor), do: entry
  end

  defp destination(actor, entry) do
    cond do
      Enum.any?(entry.read, &ContractCall.can?(actor, &1)) ->
        entry

      entry.key == :settings and Crm.Authorizer.direct?(actor, "crm.get_industry_tree") ->
        %{entry | path: "/settings/accounts?section=industries"}

      entry.key == :settings and Crm.Authorizer.direct?(actor, "crm.find_reporting_currency") ->
        %{entry | path: "/settings/accounts?section=reporting"}

      entry.key == :settings and actor != nil and CrmWeb.Live.FieldSettings.admin?(actor) ->
        %{entry | path: "/settings/accounts?section=fields"}

      entry.key == :settings and actor != nil and Crm.Metrics.admin?(actor) ->
        %{entry | path: "/settings/accounts?section=metrics"}

      true ->
        nil
    end
  end

  @forms %{
    companies: "company",
    people: "person",
    tasks: "task",
    opportunities: "opportunity",
    campaigns: "campaign",
    workflows: "workflow"
  }

  @doc "Primary forms only. The Notes and Dashboards add buttons issue commands immediately."
  @spec forms(EhosContract.Actor.t()) :: [map()]
  def forms(actor) do
    for entry <- destinations(),
        name = @forms[entry.key],
        ContractCall.can?(actor, entry.create) do
      %{
        key: entry.key,
        label: "New " <> name,
        form: name <> "-form",
        view: hd(entry.views),
        path: entry.path
      }
    end
  end

  defp destinations do
    [
      %{
        key: :companies,
        shortcut: "c",
        label: "Companies",
        path: ~p"/companies",
        icon: "hero-building-office-2",
        read: ["crm.list_companies"],
        create: "crm.add_company",
        views: [CrmWeb.CompaniesLive, CrmWeb.CompanyLive]
      },
      %{
        key: :people,
        shortcut: "p",
        label: "People",
        path: ~p"/people",
        icon: "hero-users",
        read: ["crm.list_people"],
        create: "crm.add_person",
        views: [CrmWeb.PeopleLive, CrmWeb.PersonLive]
      },
      %{
        key: :opportunities,
        shortcut: "o",
        label: "Opportunities",
        path: ~p"/opportunities",
        icon: "hero-currency-dollar",
        read: ["crm.list_opportunities"],
        create: "crm.create_opportunity",
        views: [CrmWeb.OpportunitiesLive, CrmWeb.OpportunityBoardLive, CrmWeb.OpportunityLive]
      },
      %{
        key: :tasks,
        shortcut: "t",
        label: "Tasks",
        path: ~p"/tasks",
        icon: "hero-check-circle",
        read: ["crm.page_tasks"],
        create: "crm.create_task",
        views: [CrmWeb.TasksLive, CrmWeb.TaskLive]
      },
      %{
        key: :notes,
        shortcut: "n",
        label: "Notes",
        path: ~p"/notes",
        icon: "hero-document-text",
        read: ["crm.list_notes"],
        create: "crm.create_note",
        views: [CrmWeb.NotesLive, CrmWeb.NoteLive]
      },
      %{
        key: :dashboards,
        shortcut: "d",
        label: "Dashboards",
        path: ~p"/dashboards",
        icon: "hero-chart-bar",
        read: ["crm.list_dashboards"],
        create: "crm.create_dashboard",
        views: [CrmWeb.DashboardsLive, CrmWeb.DashboardLive]
      },
      %{
        key: :workflows,
        shortcut: "w",
        label: "Workflows",
        path: ~p"/workflows",
        icon: "hero-bolt",
        read: ["crm.list_workflows"],
        create: "crm.create_workflow",
        views: [CrmWeb.WorkflowsLive, CrmWeb.WorkflowLive]
      },
      %{
        key: :campaigns,
        shortcut: "m",
        label: "Campaigns",
        path: ~p"/campaigns",
        icon: "hero-paper-airplane",
        read: ["crm.list_campaigns"],
        create: "crm.create_campaign",
        views: [CrmWeb.CampaignsLive, CrmWeb.CampaignLive]
      },
      %{
        key: :settings,
        shortcut: "s",
        label: "Settings",
        path: ~p"/settings/accounts",
        icon: "hero-adjustments-horizontal",
        read: ["crm.connected_accounts_of_member", "crm.blocklist_of_member"],
        create: nil,
        views: [CrmWeb.AccountsSettingsLive]
      }
    ]
  end
end
