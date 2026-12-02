defmodule Mydia.Repo.Migrations.ReplaceMixedLibrariesWithAnime do
  @moduledoc """
  Drops the `mixed` library type and adds the `anime` library type.

  Existing `mixed` libraries become `series` libraries (TV is what a mixed
  library most commonly held); their movie-default flag is cleared because a
  series library cannot serve movies.

  Anime libraries get their own default flag, guarded by a partial unique index
  like the movie and series flags.

  The `type` column carries a CHECK constraint listing the allowed values.
  PostgreSQL swaps the constraint; SQLite cannot alter a CHECK, so the table is
  rebuilt from its own current DDL with only the constraint replaced.
  """
  use Ecto.Migration
  import Mydia.Repo.Migrations.Helpers

  @new_types "('movies', 'series', 'anime')"
  @old_types "('movies', 'series', 'mixed', 'music', 'books', 'adult')"

  def up do
    alter table(:library_paths) do
      add :default_for_anime, :boolean, default: false, null: false
    end

    flush()

    execute "UPDATE library_paths SET default_for_movies = #{to_db_value(false)} WHERE type = 'mixed'"
    execute "UPDATE library_paths SET type = 'series' WHERE type = 'mixed'"

    # Any leftover removed type (music/books/adult) would violate the new CHECK.
    execute """
    UPDATE library_paths
       SET type = 'series', monitored = #{to_db_value(false)}, default_for_movies = #{to_db_value(false)}
     WHERE type NOT IN ('movies', 'series')
    """

    replace_type_check(@new_types)

    create unique_index(:library_paths, [:default_for_anime],
             where: "default_for_anime = true",
             name: :library_paths_single_default_for_anime
           )
  end

  def down do
    drop_if_exists index(:library_paths, [:default_for_anime],
                     name: :library_paths_single_default_for_anime
                   )

    execute "UPDATE library_paths SET type = 'series' WHERE type = 'anime'"

    replace_type_check(@old_types)

    alter table(:library_paths) do
      remove :default_for_anime
    end
  end

  defp replace_type_check(types) do
    for_database(
      postgres: fn ->
        execute "ALTER TABLE library_paths DROP CONSTRAINT IF EXISTS library_paths_type_check"

        execute "ALTER TABLE library_paths ADD CONSTRAINT library_paths_type_check CHECK (type IN #{types})"
      end,
      sqlite: fn -> sqlite_rebuild(types) end
    )
  end

  defp sqlite_rebuild(types) do
    flush()

    %{rows: [[table_sql]]} =
      repo().query!(
        "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'library_paths'"
      )

    %{rows: index_rows} =
      repo().query!(
        "SELECT sql FROM sqlite_master WHERE type = 'index' AND tbl_name = 'library_paths' AND sql IS NOT NULL"
      )

    new_table_sql =
      table_sql
      |> String.replace(
        ~r/^CREATE TABLE\s+"?library_paths"?/,
        ~s|CREATE TABLE "library_paths_new"|
      )
      |> String.replace(~r/CHECK\s*\(\s*type\s+IN\s*\([^)]*\)\s*\)/i, "CHECK(type IN #{types})")

    preserving_fk_children(:library_paths, fn ->
      execute new_table_sql
      execute "INSERT INTO library_paths_new SELECT * FROM library_paths"
      execute "DROP TABLE library_paths"
      execute "ALTER TABLE library_paths_new RENAME TO library_paths"
      Enum.each(index_rows, fn [index_sql] -> execute index_sql end)
    end)
  end
end
