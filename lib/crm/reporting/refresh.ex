defmodule Crm.Reporting.Client do
  @moduledoc "The fixed, public ECB daily feed."
  @doc "Returns bounded daily XML or a content-free failure."
  @callback fetch() :: {:ok, binary()} | {:error, :unavailable}
  @impl_module Application.compile_env!(:crm, __MODULE__)
  def current, do: @impl_module
end

defmodule Crm.Reporting.ClientImpl do
  @moduledoc "No credentials, redirects, decompression or caller-controlled request data."
  @behaviour Crm.Reporting.Client
  @impl true
  def fetch do
    request =
      Req.new(
        url: Crm.Reporting.Feed.source(),
        redirect: false,
        retry: false,
        raw: true,
        compressed: false,
        receive_timeout: 5000,
        into: &chunk/2
      )
      |> EhosContract.Auth.Egress.attach()

    case Req.get(request) do
      {:ok, %{status: 200, body: body}} when is_binary(body) -> {:ok, body}
      _ -> {:error, :unavailable}
    end
  end

  defp chunk({:data, data}, {req, res}) do
    if byte_size(res.body) + byte_size(data) <= 32768 do
      {:cont, {req, %{res | body: res.body <> data}}}
    else
      {:halt, {req, %{res | body: :too_large}}}
    end
  end
end

defmodule Crm.Reporting.Refresh do
  @moduledoc "Retry public feed failures independently of customer requests."
  use Oban.Worker,
    queue: :default,
    max_attempts: 4,
    unique: [period: 600, states: [:available, :executing, :scheduled, :retryable]]

  import Ecto.Query
  @impl true
  def timeout(_), do: 20_000
  @impl true
  def perform(_), do: refresh(Crm.Reporting.Client.current())

  @spec refresh(module()) :: :ok | {:error, atom()}
  def refresh(client) do
    started = EhosContract.Clock.now()

    with {:ok, body} <- client.fetch(),
         {:ok, _} <- Crm.Reporting.Import.ingest(body, started),
         do: :ok
  end

  def failed? do
    worker = Oban.Worker.to_string(__MODULE__)

    Crm.Repo.one(
      from j in Oban.Job,
        where:
          j.worker == ^worker and
            (j.state in ["completed", "retryable", "discarded"] or
               (j.state == "executing" and j.attempt > 1)),
        order_by: [desc: j.attempted_at, desc: j.id],
        limit: 1,
        select: j.state
    ) in ["retryable", "discarded", "executing"]
  end
end
