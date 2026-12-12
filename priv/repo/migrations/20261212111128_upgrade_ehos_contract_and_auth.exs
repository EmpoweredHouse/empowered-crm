defmodule Crm.Repo.Migrations.UpgradeEhosContractAndAuth do
  use Ecto.Migration

  def up do
    EhosContract.Migrations.up(version: 8)
    EhosContract.Auth.Migrations.up(version: 5)
  end

  def down do
    EhosContract.Auth.Migrations.down(version: 4)
    EhosContract.Migrations.down(version: 6)
  end
end
