defmodule Mydia.Repo.Migrations.AddIndexerNamesToLibraryPaths do
  use Ecto.Migration

  def change do
    alter table(:library_paths) do
      # JSON list of indexer names (Mydia.Settings.StringListType): Prowlarr or
      # Jackett indexer names, or a Mydia indexer config's name for all of it.
      # When set, the library searches only those.
      add :indexer_names, :text
    end
  end
end
