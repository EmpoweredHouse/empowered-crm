defmodule Crm.OpportunityViews.Definition do
  @moduledoc "The wire representation is canonical JSON with sorted, distinct stage names."
  @spec parse(term()) :: map() | nil
  def parse(json) when is_binary(json) and byte_size(json) <= 256 do
    %{type: {:enum, choices}} =
      Map.fetch!(EhosContract.Codec.values(Crm.Domain), :opportunity_stage)

    allowed = Enum.map(choices, fn {stage, _} -> to_string(stage) end)

    with {:ok, %{"stages" => [_ | _] = stages} = data} <- Jason.decode(json),
         true <- Enum.all?(stages, &(&1 in allowed)),
         true <- stages == Enum.sort(Enum.uniq(stages)),
         true <- company?(data),
         true <- json == encode(stages, data["company_id"]) do
      data
    else
      _ -> nil
    end
  end

  def parse(_), do: nil

  defp company?(%{"company_id" => id}) when is_binary(id),
    do: Ecto.UUID.cast(id) == {:ok, id} and byte_size(id) == 36

  defp company?(data), do: not Map.has_key?(data, "company_id")

  @spec encode([String.t()], String.t() | nil) :: String.t()
  def encode(stages, company) when company in [nil, ""],
    do: Jason.encode!(%{"stages" => Enum.sort(stages)})

  def encode(stages, company),
    do: Jason.encode!(%{"company_id" => company, "stages" => Enum.sort(stages)})
end
