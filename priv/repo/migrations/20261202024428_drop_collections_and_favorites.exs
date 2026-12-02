defmodule Mydia.Repo.Migrations.DropCollectionsAndFavorites do
  use Ecto.Migration
  import Mydia.Repo.Migrations.Helpers

  # Collections (manual, smart, the per-user Favorites collection and the
  # sidebar sections built on pinned smart collections) were removed, along
  # with the import list option that added items to one. Not reversible: the
  # data is gone.
  def up do
    drop_target_collection_column()

    drop_if_exists table(:collection_items)
    drop_if_exists table(:collections)
    # Superseded by collections long ago and kept only for rollback.
    drop_if_exists table(:user_favorites)
  end

  def down, do: :ok

  # SQLite cannot drop a column that carries a foreign key, and once
  # `collections` is gone the dangling reference fails every write to
  # `import_lists`, NULL or not. So SQLite rebuilds the table without it.
  defp drop_target_collection_column do
    recreate_table(
      table: :import_lists,
      primary_key: false,
      columns: [
        {:id, :binary_id, [primary_key: true]},
        {:name, :text, [null: false]},
        {:type, :text, [null: false]},
        {:media_type, :text, [null: false]},
        {:enabled, :boolean, [default: true, null: false]},
        {:sync_interval, :integer, [default: 360, null: false]},
        {:auto_add, :boolean, [default: false, null: false]},
        {:monitored, :boolean, [default: true, null: false]},
        {:config, :map, [default: %{}]},
        {:last_synced_at, :utc_datetime, []},
        {:sync_error, :text, []},
        {:quality_profile_id, :binary_id,
         [references: {:quality_profiles, [type: :binary_id, on_delete: :nilify_all]}]},
        {:library_path_id, :binary_id,
         [references: {:library_paths, [type: :binary_id, on_delete: :nilify_all]}]}
      ],
      indexes: [
        [:type],
        [:media_type],
        [:enabled],
        {[:type, :media_type], unique: true, name: :import_lists_type_media_type_unique}
      ],
      postgres: [
        "DROP INDEX IF EXISTS import_lists_target_collection_id_index",
        "ALTER TABLE import_lists DROP COLUMN IF EXISTS target_collection_id"
      ]
    )
  end
end
