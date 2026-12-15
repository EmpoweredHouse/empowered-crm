defmodule Crm.Explanations.Access do
  @moduledoc "Explicit unrestricted grants for both the original and the current source set."
  alias Crm.{Authorizer, Bookings, CustomValues, WorkspaceViews}
  @abv "crm.explain_company_abv"
  @company "crm.explain_company_metric"
  @opportunity "crm.explain_opportunity_metric"
  @spec actions() :: [binary()]
  def actions, do: [@abv, @company, @opportunity]

  @spec allowed?(struct(), binary(), map()) :: boolean()
  def allowed?(actor, name, p) do
    base?(actor, name) and (is_nil(p[:reference]) or history?(actor, name)) and
      (is_nil(p[:view_id]) or
         Enum.all?(
           ~w(crm.page_companies crm.list_workspace_views crm.find_workspace_view),
           &Authorizer.direct?(actor, &1)
         ))
  end

  defp base?(actor, @abv), do: Bookings.allowed?(actor, @abv)

  defp base?(actor, name) do
    Enum.all?([name, "crm.list_metrics", "crm.find_metric"], &Authorizer.direct?(actor, &1)) and
      CustomValues.allowed?(actor, kind(name), :current)
  end

  defp history?(_, @abv), do: true
  defp history?(actor, name), do: CustomValues.allowed?(actor, kind(name), :history)
  defp kind(@company), do: :company
  defp kind(@opportunity), do: :opportunity

  @spec view(struct(), map(), binary()) :: {:ok, integer() | nil} | nil
  def view(_, %{surface: "detail", view_id: nil}, _), do: {:ok, nil}

  def view(actor, %{view_id: id}, metric) when is_binary(id) do
    with %{kind: :company, definition: json, revision: n} <- WorkspaceViews.find(actor, id),
         true <- ("metric:" <> metric) in Jason.decode!(json)["columns"],
         %{payload: %{"revision" => ^n}, type: type} <-
           List.last(Crm.Explanations.History.stream(:workspace_directory_view, id)),
         true <- String.ends_with?(type, [".workspace_view_published", ".workspace_view_revised"]),
         do: {:ok, n},
         else: (_ -> nil)
  end

  def view(_, _, _), do: nil
end
