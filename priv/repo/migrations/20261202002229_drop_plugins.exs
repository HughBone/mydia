defmodule Mydia.Repo.Migrations.DropPlugins do
  use Ecto.Migration

  # The WebAssembly plugin system was removed. Its tables, queued jobs and
  # events have no reader left. Not reversible: the data is gone.
  #
  # Children before parents, so the foreign keys never block a drop.
  @tables ~w(
    plugin_shelf_dismissals
    plugin_shelf_items
    plugin_shelves
    plugin_write_journal
    plugin_pending_writes
    plugin_write_grants
    plugin_account_links
    plugin_kv
    plugin_logs
    plugin_user_connections
    plugin_instances
    plugin_sources
    plugin_configs
  )

  @workers ~w(
    Mydia.Jobs.PluginScheduler
    Mydia.Jobs.PluginUpdateCheck
    Mydia.Jobs.PluginLogCleanup
    Mydia.Jobs.ShelfFill
  )

  def up do
    for name <- @tables, do: drop_if_exists(table(name))

    workers = Enum.map_join(@workers, ", ", &"'#{&1}'")
    execute "DELETE FROM oban_jobs WHERE worker IN (#{workers})"
    execute "DELETE FROM events WHERE type LIKE 'plugin.%'"
  end

  def down, do: :ok
end
