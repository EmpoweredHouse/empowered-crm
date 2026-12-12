defmodule Crm.Repo.Migrations.AddEhosContract do
  use Ecto.Migration

  def up, do: EhosContract.Migrations.up(version: 4)

  def down, do: EhosContract.Migrations.down()
end
