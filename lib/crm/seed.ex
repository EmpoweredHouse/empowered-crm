defmodule Crm.Seed do
  @moduledoc """
  Fills the application's schema with data to try it on, in an ephemeral environment of EHOS
  only, never in production (`needs.database.seed` in `ehos.yaml`, eh-os D-98).

  EHOS runs it after the migration, from the application's image, as the schema's owner:
  `/app/bin/crm eval "Crm.Seed.run()"`. It runs `priv/repo/seeds.exs` with
  `Crm.Repo` started, and nothing else of the application: not its endpoint, its
  contract engine or Oban. So the script writes the rows the application owns itself, and a
  business fact, an event a contract declares, is not seeded through it.

  - **It runs at every start of the workload**, so what the script adds it must add once, with
    an upsert or `on_conflict: :nothing`, and quickly, since each start waits for it.
  - **It changes data, never the schema**, though it could: migrations do that.
  - **It ships in every image**, production's included, so it holds no real data, no
    credentials and no secrets.

  `EHOS_SEED_PROFILE` names the seed profile of the template the environment was made from, when
  it names one, for the script to choose what it adds by.
  """

  @app :crm

  @doc "Runs `priv/repo/seeds.exs` with `Crm.Repo` started."
  @spec run() :: :ok
  def run do
    Application.load(@app)
    script = Application.app_dir(@app, "priv/repo/seeds.exs")

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Crm.Repo, fn _repo ->
        if File.exists?(script), do: Code.eval_file(script)
      end)

    :ok
  end
end
