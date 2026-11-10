defmodule Crm.Repo.Migrations.UpgradeEhOsContractToV5 do
  use Ecto.Migration

  def up, do: EhOsContract.Migrations.up(version: 5)

  def down, do: EhOsContract.Migrations.down(version: 5)
end
