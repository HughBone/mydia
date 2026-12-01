defmodule Mydia.Repo.Migrations.DropStorageBackends do
  use Ecto.Migration

  # S3 storage backends were removed; libraries are local directories only.
  def up do
    drop_if_exists unique_index(:storage_backends, [:name])
    drop_if_exists table(:storage_backends)
  end

  def down, do: :ok
end
