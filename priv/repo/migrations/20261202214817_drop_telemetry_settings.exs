defmodule Mydia.Repo.Migrations.DropTelemetrySettings do
  @moduledoc """
  Removes what the deleted update check, crash reporter and feedback form left
  behind: their config_settings rows (the update check's install ID among
  them) and any queued update-check job, whose worker no longer exists.
  """
  use Ecto.Migration

  @keys ~w(update_check.enabled update_check.install_id crash_reporting.enabled feedback.enabled)

  def up do
    keys = Enum.map_join(@keys, ", ", &"'#{&1}'")
    execute "DELETE FROM config_settings WHERE key IN (#{keys})"
    execute "DELETE FROM oban_jobs WHERE worker = 'Mydia.Jobs.UpdateCheck'"
  end

  def down, do: :ok
end
