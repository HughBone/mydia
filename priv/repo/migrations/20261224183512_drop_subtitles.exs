defmodule Mydia.Repo.Migrations.DropSubtitles do
  @moduledoc """
  Subtitle handling is gone from Mydia: provider search and download, uploads,
  extraction, sidecar adoption, per-track offsets and the subtitle language
  setting. Drops their tables, their queued jobs and the stored language
  setting. Subtitle files on disk are untouched.

  Not reversible: the rows only described files Mydia no longer tracks.
  """
  use Ecto.Migration

  def up do
    execute "DELETE FROM oban_jobs WHERE worker LIKE 'Mydia.Jobs.Subtitle%'"
    execute "DELETE FROM config_settings WHERE key = 'downloads.subtitle_language'"

    drop_if_exists table(:subtitle_track_settings)
    drop_if_exists table(:subtitle_language_preferences)
    drop_if_exists table(:subtitle_provider_configs)
    drop_if_exists table(:subtitles)
    drop_if_exists table(:media_hashes)
  end

  def down do
    raise Ecto.MigrationError, "subtitle tables cannot be restored"
  end
end
