defmodule Crm.Repo.Migrations.UpgradeEhosContractToV5 do
  use Ecto.Migration

  def up, do: EhosContract.Migrations.up(version: 5)

  def down, do: EhosContract.Migrations.down(version: 5)
end
