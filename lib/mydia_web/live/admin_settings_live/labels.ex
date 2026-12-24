defmodule MydiaWeb.AdminSettingsLive.Labels do
  @moduledoc """
  Translated labels for the settings page.

  The page keys settings and categories by their English names (they are
  matched in events and `phx-value-*` attributes), so display text goes through
  these functions instead of the data. Config keys and env var names are data
  and stay untranslated.
  """
  use Gettext, backend: MydiaWeb.Gettext

  @doc "The heading of a settings category."
  def category(name)
  def category("Server"), do: gettext("Server")
  def category("Database"), do: gettext("Database")
  def category("Authentication"), do: gettext("Authentication")
  def category("Media"), do: gettext("Media")
  def category("Downloads"), do: gettext("Downloads")
  def category("Notifications"), do: gettext("Notifications")
  def category("Library"), do: gettext("Library")
  def category(name), do: name

  @doc "The label of the setting with config key `key`."
  def label(key)
  def label("server.port"), do: gettext("Port")
  def label("server.host"), do: gettext("Host")
  def label("server.url_scheme"), do: gettext("URL Scheme")
  def label("server.url_host"), do: gettext("URL Host")
  def label("database.path"), do: gettext("Database Path")
  def label("database.pool_size"), do: gettext("Pool Size")
  def label("auth.local_enabled"), do: gettext("Local Auth Enabled")
  def label("auth.oidc_enabled"), do: gettext("OIDC Enabled")
  def label("media.movies_path"), do: gettext("Movies Path")
  def label("media.tv_path"), do: gettext("TV Path")
  def label("downloads.monitor_interval_minutes"), do: gettext("Monitor Interval (minutes)")
  def label("downloads.min_seeders"), do: gettext("Minimum Seeders (automatic search)")
  def label("downloads.anime_dual_audio"), do: gettext("Prefer Dual Audio for Anime")
  def label("library.auto_repair_enabled"), do: gettext("Auto-Repair Database Issues")
  def label("library.auto_repair_threshold"), do: gettext("Auto-Repair Threshold")
  def label(key), do: key

  @doc "The help text of the setting with config key `key`, or nil."
  def description(key)

  def description("downloads.min_seeders"),
    do:
      gettext(
        ~s(Minimum seeders a result must report for automatic searches to consider it. This is a hard filter applied before ranking, so a torrent below it is removed rather than demoted. Manual searches have their own control, and Usenet results report no seeders at all and are exempt. 0, the default, filters nothing. Careful above 0: some indexers report 0 when they mean "unknown" rather than "dead", so a floor can silently empty their results.)
      )

  def description("downloads.anime_dual_audio"),
    do:
      gettext(
        "For monitored anime, search grabs a release with both English and Japanese audio whenever one is available, ahead of resolution and every other preference. When none is offered it falls back to the download audio language. Off by default."
      )

  def description("library.auto_repair_enabled"),
    do:
      gettext(
        "Automatically queue a library re-scan on startup when database issues (orphaned files) are detected"
      )

  def description("library.auto_repair_threshold"),
    do: gettext("Minimum number of issues required to trigger auto-repair")

  def description(_key), do: nil
end
