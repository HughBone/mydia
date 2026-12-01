defmodule Mydia.Repo.Migrations.DropCardigann do
  use Ecto.Migration

  # The built-in Cardigann indexer engine was removed. Its tables and saved
  # settings have no reader left. Not reversible: the data is gone.
  def up do
    drop_if_exists table(:cardigann_search_sessions)
    drop_if_exists table(:cardigann_definitions)

    execute "DELETE FROM config_settings WHERE category = 'cardigann' OR key LIKE 'cardigann.%'"
  end

  def down, do: :ok
end
