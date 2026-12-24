defmodule Mydia.Repo.Migrations.DropSubtitleResync do
  @moduledoc """
  Automatic subtitle re-sync is gone, along with the NIF that ran it. Its queued
  jobs would fail on arrival, and the outcome columns it recorded on
  `subtitle_track_settings` have no reader. The per-track manual offset in the
  same table stays. None of the three columns is indexed, so a plain DROP
  COLUMN works on both adapters.
  """
  use Ecto.Migration

  def up do
    execute "DELETE FROM oban_jobs WHERE worker = 'Mydia.Jobs.SubtitleResync'"

    alter table(:subtitle_track_settings) do
      remove :resync_state
      remove :resync_score
      remove :resync_at
    end
  end

  def down do
    alter table(:subtitle_track_settings) do
      add :resync_state, :text
      add :resync_score, :float
      add :resync_at, :utc_datetime
    end
  end
end
