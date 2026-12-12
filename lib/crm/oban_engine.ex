defmodule Crm.ObanEngine do
  @moduledoc """
  Runs EHOS trash timers through Crm.TrashTimer at fetch time only. The stored
  worker and args must stay intact for EHOS replay and Oban uniqueness, including
  jobs already queued at upgrade. All other work uses the standard Basic engine.
  """

  @behaviour Oban.Engine
  alias Oban.Engines.Basic

  for {name, arity} <- Oban.Engine.behaviour_info(:callbacks),
      name != :fetch_jobs,
      {name, arity} in Basic.__info__(:functions) do
    args = Macro.generate_arguments(arity, __MODULE__)
    @impl Oban.Engine
    defdelegate unquote(name)(unquote_splicing(args)), to: Basic
  end

  @impl Oban.Engine
  def fetch_jobs(conf, meta, running) do
    with {:ok, {next, jobs}} <- Basic.fetch_jobs(conf, meta, running) do
      {:ok, {next, Enum.map(jobs, &select_worker/1)}}
    end
  end

  @managers for family <- ~w(people companies opportunities tasks notes dashboards attachments),
                do: "crm.#{family}:process_manager:empty_trash"

  defp select_worker(
         %Oban.Job{
           worker: "EhosContract.TimerJob",
           args: %{"process_manager" => manager, "timer" => "purge"}
         } = job
       )
       when manager in @managers,
       do: %{job | worker: Oban.Worker.to_string(Crm.TrashTimer)}

  defp select_worker(job), do: job
end
