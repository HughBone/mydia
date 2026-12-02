defmodule Mydia.Repo.Migrations.AddIndexerSelectionToLibraryPaths do
  use Ecto.Migration

  def change do
    alter table(:library_paths) do
      # Indexer config id => Prowlarr indexer ids ([] = everything that config
      # searches). An empty map means the library searches every enabled indexer.
      add :indexer_selection, :map, default: %{}
    end
  end
end
