defmodule Mydia.Repo.Migrations.DropUpgradeSearches do
  use Ecto.Migration
  import Mydia.Repo.Migrations.Helpers

  # Monitoring now only ever searches for media that is missing. The daily
  # upgrade sweep and the search modes it queued are gone, so their queued
  # jobs would fail on arrival, and their backoff buckets and pacing columns
  # have no reader. Not reversible: the queue entries are dropped, not paused.
  @upgrade_modes ~w(upgrade upgrade_episode upgrade_season)
  @search_workers ~w(Mydia.Jobs.MovieSearch Mydia.Jobs.TVShowSearch)
  @backoff_types ~w(
    movie_upgrade
    episode_upgrade
    season_upgrade
    movie_language_upgrade
    episode_language_upgrade
    season_language_upgrade
  )

  def up do
    execute "DELETE FROM oban_jobs WHERE worker = 'Mydia.Jobs.UpgradeSweep'"

    mode = if postgres?(), do: "args->>'mode'", else: "json_extract(args, '$.mode')"

    execute """
    DELETE FROM oban_jobs
    WHERE worker IN (#{quoted(@search_workers)}) AND #{mode} IN (#{quoted(@upgrade_modes)})
    """

    execute "DELETE FROM search_backoffs WHERE resource_type IN (#{quoted(@backoff_types)})"

    # SQLite refuses to drop an indexed column, so the indexes go first.
    for table <- [:media_items, :episodes],
        column <- [:last_upgrade_check_at, :last_language_check_at] do
      drop_if_exists index(table, [column])

      alter table(table) do
        remove column
      end
    end
  end

  def down, do: :ok

  defp quoted(values), do: Enum.map_join(values, ", ", &"'#{&1}'")
end
