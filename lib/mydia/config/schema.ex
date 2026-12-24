defmodule Mydia.Config.Schema do
  @moduledoc """
  Configuration schema with embedded schemas for type safety and validation.
  Defines defaults for all application settings.
  """

  use Ecto.Schema
  import Ecto.Changeset

  require Logger

  alias Mydia.Config.Schema.{DownloadClientChangeset, PathMappingChangeset}
  alias Mydia.Indexers.NewznabEndpoint

  @primary_key false

  # Lower bound for an automatic library scan interval, in seconds. Mirrors the
  # floor enforced by Mydia.Settings.LibraryPath, which is the database-layer
  # guarantee. Configured values below it are clamped rather than rejected: see
  # clamp_scan_interval/1.
  @min_scan_interval 900

  # Upper bound for a library display name, in characters. Matches the cap in
  # Mydia.Settings.LibraryPath; see clamp_library_name/1.
  @max_library_name_length 60

  # Music, books, and adult library support was removed. These three values stay
  # accepted by the config schema, and only by the config schema, because config
  # is loaded by Mydia.Application before the supervision tree starts and
  # Config.Loader.load!/1 raises on an invalid changeset. Rejecting a value that
  # worked in a released version would put an upgrading instance into a boot
  # crash loop over a library it can no longer serve. Coerce and say so, exactly
  # as clamp_scan_interval/1 does.
  @removed_library_types [:music, :books, :adult]

  @season_monitoring_values ~w(all first future none)

  @doc """
  Valid season monitoring values.

  Exposed so `Mydia.Accounts.UserPreference` and the add UI validate against the
  same list this schema does, rather than each keeping its own copy.
  """
  def season_monitoring_values, do: @season_monitoring_values

  @type t :: %__MODULE__{
          server: __MODULE__.Server.t() | nil,
          database: __MODULE__.Database.t() | nil,
          auth: __MODULE__.Auth.t() | nil,
          media: __MODULE__.Media.t() | nil,
          metadata: __MODULE__.Metadata.t() | nil,
          downloads: __MODULE__.Downloads.t() | nil,
          logging: __MODULE__.Logging.t() | nil,
          oban: __MODULE__.Oban.t() | nil,
          proxy: __MODULE__.Proxy.t() | nil,
          download_clients: [__MODULE__.DownloadClient.t()],
          indexers: [__MODULE__.Indexer.t()],
          media_servers: [__MODULE__.MediaServer.t()],
          library_paths: [__MODULE__.LibraryPath.t()],
          path_mappings: [__MODULE__.PathMapping.t()],
          tracker_rules: [__MODULE__.TrackerRule.t()]
        }

  embedded_schema do
    embeds_one :server, Server, on_replace: :update, primary_key: false do
      @type t :: %__MODULE__{}
      field :port, :integer, default: 4000
      field :host, :string, default: "0.0.0.0"
      field :url_scheme, :string, default: "http"
      field :url_host, :string, default: "localhost"
      field :secret_key_base, :string
      field :guardian_secret_key, :string
    end

    # Only path and pool_size are operator-configurable. Every other SQLite
    # setting is pinned in Mydia.DB.Baseline, because journal mode and
    # transaction mode are correctness settings rather than tuning knobs.
    # See issue #503.
    embeds_one :database, Database, on_replace: :update, primary_key: false do
      @type t :: %__MODULE__{}
      field :path, :string, default: "mydia_dev.db"
      field :pool_size, :integer, default: 5
    end

    embeds_one :auth, Auth, on_replace: :update, primary_key: false do
      @type t :: %__MODULE__{}
      field :local_enabled, :boolean, default: true
      field :oidc_enabled, :boolean, default: false
      field :oidc_issuer, :string
      field :oidc_discovery_document_uri, :string
      field :oidc_client_id, :string
      field :oidc_client_secret, :string
      field :oidc_redirect_uri, :string
      field :oidc_scopes, :string, default: "openid profile"
      field :jwt_ttl_days, :integer, default: 30
      field :jwt_allowed_drift, :integer, default: 2000
    end

    embeds_one :media, Media, on_replace: :update, primary_key: false do
      @type t :: %__MODULE__{}
      # Legacy paths - prefer LIBRARY_PATH_* env vars instead
      field :movies_path, :string
      field :tv_path, :string
      field :movies_auto_organize, :boolean, default: false
      field :tv_auto_organize, :boolean, default: false
      field :auto_search_on_add, :boolean, default: true
      field :default_season_monitoring, :string, default: "all"
      field :monitor_by_default, :boolean, default: true
      field :season_refresh_threshold_hours, :integer, default: 24
      field :completed_show_refresh_threshold_hours, :integer, default: 168
      # How long a trashed media file is held before Mydia.Jobs.TrashCleanup
      # deletes the row and the bytes. 0 purges on the next daily run.
      field :trash_retention_days, :integer, default: 30
    end

    embeds_one :metadata, Mydia.Config.Schema.Metadata, on_replace: :update

    embeds_one :downloads, Downloads, on_replace: :update, primary_key: false do
      @type t :: %__MODULE__{}
      field :monitor_interval_minutes, :integer, default: 2
      # Default TTL (in days) applied when a `release_blacklist` row is
      # inserted without an explicit `expires_at`. See `Mydia.Downloads.Blacklists`
      # (#123).
      field :release_blacklist_default_ttl_days, :integer, default: 30
      # How many consecutive system auto-rejections (see
      # Mydia.Jobs.DownloadMonitor) one media item may accrue before Mydia
      # stops auto-rejecting it. Bounds a systematic false positive to this
      # many releases instead of the item's entire search result set.
      field :auto_reject_limit, :integer, default: 3
      # Minimum seeder count an automatic (background) search result must
      # report before Mydia will consider it. `Mydia.Indexers.search_all/2`
      # applies it as a hard filter, before deduplication and ranking, so a
      # release below the floor is dropped rather than demoted. Manual search
      # has its own control in the search UI and does not read this.
      #
      # The default of 0 filters nothing, which is also what Usenet needs:
      # NZB results carry no seeder count and are exempt from the filter.
      #
      # Read this before raising it. Some torrent adapters report 0 to mean
      # "unknown" rather than "dead": Jackett maps an empty field to 0 (`Mydia.Indexers.Adapter.Jackett`). Any
      # nonzero floor therefore discards every result such indexers return
      # without a parsed seeder count, which can look like an indexer that
      # stopped working.
      field :min_seeders, :integer, default: 0

      # Which audio a release should carry for search and upgrades to prefer:
      # "original", the item's own language, or a language code, which prefers
      # that dub and falls back to the original. nil means no preference. A show
      # can override it with media_items.download_audio_language. See
      # Mydia.Media.AudioLanguagePolicy.
      field :audio_language, :string, default: "original"

      # When true, search for a monitored anime item (category anime_series or
      # anime_movie) prefers a release carrying both English and Japanese audio
      # over every other release, falling back to audio_language ordering when
      # none is offered. See Mydia.Media.AudioLanguagePolicy.release_rank/2.
      field :anime_dual_audio, :boolean, default: false

      # Which subtitle languages to go and get, most preferred first. Read by
      # the season bulk fetch to decide what a file is missing, and by the
      # search modal to seed its language chips.
      #
      # Unlike audio_language this takes no "original" sentinel. It names
      # languages to acquire, and resolving "original" per item would make a
      # bulk run's target set depend on metadata that may be absent.
      field :subtitle_language, {:array, :string}, default: ["en"]
    end

    embeds_one :logging, Mydia.Config.Schema.Logging, on_replace: :update
    embeds_one :oban, Mydia.Config.Schema.Oban, on_replace: :update

    embeds_one :proxy, Mydia.Config.Schema.Proxy, on_replace: :update

    embeds_many :download_clients, DownloadClient, on_replace: :delete, primary_key: false do
      @type t :: %__MODULE__{}
      field :name, :string

      field :type, Ecto.Enum,
        values: [
          :qbittorrent,
          :transmission,
          :rqbit,
          :rtorrent,
          :sabnzbd,
          :nzbget,
          :blackhole,
          :debrid
        ]

      field :enabled, :boolean, default: true
      field :priority, :integer, default: 1
      field :host, :string
      field :port, :integer
      field :use_ssl, :boolean, default: false
      field :url_base, :string
      field :web_ui_url, :string
      field :username, :string
      field :password, :string
      field :api_key, :string
      field :category, :string
      field :download_directory, :string
      field :connection_settings, :map, default: %{}

      # What Mydia does with torrents in this client that it did not add.
      # See `Mydia.Downloads.ExternalPolicy` and issue #531.
      field :external_torrents, Ecto.Enum,
        values: [:auto, :adopt, :category_only, :ignore],
        default: :auto
    end

    embeds_many :indexers, Indexer, on_replace: :delete, primary_key: false do
      @type t :: %__MODULE__{}
      field :name, :string
      field :type, Ecto.Enum, values: [:prowlarr, :jackett, :newznab, :public]
      field :enabled, :boolean, default: true
      field :priority, :integer, default: 1
      field :base_url, :string
      field :api_key, :string
      field :indexer_ids, {:array, :string}
      field :categories, {:array, :string}
      field :rate_limit, :integer
      field :timeout, :integer, default: 30000
      field :connection_settings, :map, default: %{}
    end

    embeds_many :subtitle_providers, SubtitleProvider, on_replace: :delete, primary_key: false do
      @type t :: %__MODULE__{}
      field :name, :string
      field :type, :string
      field :enabled, :boolean, default: true
      field :priority, :integer, default: 0
      field :username, :string
      field :password, :string
      field :api_key, :string
    end

    embeds_many :media_servers, MediaServer, on_replace: :delete, primary_key: false do
      @type t :: %__MODULE__{}
      field :name, :string
      field :type, Ecto.Enum, values: [:jellyfin]
      field :enabled, :boolean, default: true
      field :url, :string
      field :token, :string
    end

    embeds_many :library_paths, LibraryPath, on_replace: :delete, primary_key: false do
      @type t :: %__MODULE__{}
      field :path, :string
      field :name, :string
      # Keeps @removed_library_types (:music, :books, :adult) even though
      # Mydia.Settings.LibraryPath no longer stores them. Narrowing this enum
      # would crash-loop an upgrading instance instead of letting
      # coerce_removed_library_types/1 downgrade the entry. See the attribute.
      # :mixed is likewise kept only so an old config loads; it becomes :series.
      field :type, Ecto.Enum, values: [:movies, :series, :anime, :mixed, :music, :books, :adult]
      field :monitored, :boolean, default: true
      field :scan_interval, :integer
      field :default_for_movies, :boolean, default: false
      field :default_for_series, :boolean, default: false
      field :default_for_anime, :boolean, default: false
      # Makes this library the default for its own type (movies, series or
      # anime): shorthand for the matching default_for_* flag. Applied to the
      # database at boot by Mydia.Library.LibraryPathSync.
      field :is_default, :boolean, default: false
      # Indexer names (Prowlarr/Jackett indexers, or a Mydia indexer for all of
      # it) the library searches. Unset or empty means every enabled indexer.
      field :indexer_names, {:array, :string}
    end

    embeds_many :path_mappings, PathMapping, on_replace: :delete, primary_key: false do
      @type t :: %__MODULE__{}
      field :remote_prefix, :string
      field :local_prefix, :string
    end

    embeds_many :tracker_rules, Mydia.Config.Schema.TrackerRule, on_replace: :delete
  end

  @doc """
  Builds a changeset for the configuration schema.
  Validates types and required fields.
  """
  def changeset(config \\ %__MODULE__{}, attrs) do
    config
    |> cast(attrs, [])
    |> cast_embed(:server, with: &server_changeset/2)
    |> cast_embed(:database, with: &database_changeset/2)
    |> cast_embed(:auth, with: &auth_changeset/2)
    |> cast_embed(:media, with: &media_changeset/2)
    |> cast_embed(:metadata)
    |> cast_embed(:downloads, with: &downloads_changeset/2)
    |> cast_embed(:logging)
    |> cast_embed(:oban)
    |> cast_embed(:proxy)
    |> cast_embed(:download_clients, with: &DownloadClientChangeset.changeset/2)
    |> cast_embed(:indexers, with: &indexer_changeset/2)
    |> cast_embed(:subtitle_providers, with: &subtitle_provider_changeset/2)
    |> cast_embed(:media_servers, with: &media_server_changeset/2)
    |> cast_embed(:library_paths, with: &library_path_changeset/2)
    |> cast_embed(:path_mappings, with: &PathMappingChangeset.changeset/2)
    |> cast_embed(:tracker_rules)
    |> validate_configuration()
  end

  defp server_changeset(schema, attrs) do
    schema
    |> cast(attrs, [
      :port,
      :host,
      :url_scheme,
      :url_host,
      :secret_key_base,
      :guardian_secret_key
    ])
    |> validate_required([:port, :host, :url_scheme, :url_host])
    |> validate_number(:port, greater_than: 0, less_than: 65536)
    |> validate_inclusion(:url_scheme, ["http", "https"])
  end

  defp database_changeset(schema, attrs) do
    schema
    |> cast(attrs, [:path, :pool_size])
    |> validate_required([:path, :pool_size])
    |> validate_number(:pool_size, greater_than: 0)
  end

  defp auth_changeset(schema, attrs) do
    schema
    |> cast(attrs, [
      :local_enabled,
      :oidc_enabled,
      :oidc_issuer,
      :oidc_discovery_document_uri,
      :oidc_client_id,
      :oidc_client_secret,
      :oidc_redirect_uri,
      :oidc_scopes,
      :jwt_ttl_days,
      :jwt_allowed_drift
    ])
    |> validate_required([:local_enabled, :oidc_enabled])
    |> validate_oidc_config()
    |> validate_number(:jwt_ttl_days, greater_than: 0)
    |> validate_number(:jwt_allowed_drift, greater_than_or_equal_to: 0)
  end

  defp media_changeset(schema, attrs) do
    schema
    |> cast(attrs, [
      :movies_path,
      :tv_path,
      :movies_auto_organize,
      :tv_auto_organize,
      :auto_search_on_add,
      :default_season_monitoring,
      :monitor_by_default,
      :season_refresh_threshold_hours,
      :completed_show_refresh_threshold_hours,
      :trash_retention_days
    ])
    # movies_path and tv_path are optional legacy fields
    |> validate_number(:season_refresh_threshold_hours, greater_than: 0)
    |> validate_number(:completed_show_refresh_threshold_hours, greater_than: 0)
    |> validate_inclusion(:default_season_monitoring, @season_monitoring_values)
    # Required as well as non-negative: `validate_number/3` skips nil, and an
    # explicit null in the YAML or the overlay would reach
    # `Library.purge_old_trashed_media_files/1`, where `-nil` crashes the
    # daily `TrashCleanup` run rather than failing at config load.
    |> validate_required([:trash_retention_days])
    |> validate_number(:trash_retention_days, greater_than_or_equal_to: 0)
  end

  defp downloads_changeset(schema, attrs) do
    schema
    |> cast(attrs, [
      :monitor_interval_minutes,
      :release_blacklist_default_ttl_days,
      :auto_reject_limit,
      :min_seeders,
      :audio_language,
      :anime_dual_audio
    ])
    |> validate_number(:monitor_interval_minutes, greater_than: 0)
    |> validate_number(:release_blacklist_default_ttl_days, greater_than: 0)
    |> validate_number(:auto_reject_limit, greater_than: 0)
    # Not greater_than: 0 — 0 is the default and means "filter nothing".
    # A negative floor is meaningless, so it is rejected at config time
    # rather than silently behaving like 0.
    |> validate_number(:min_seeders, greater_than_or_equal_to: 0)
    |> validate_download_audio_language()
    # A scoped cast with empty_values disabled: the default would drop a stray
    # "" from the array before validate_subtitle_language/1 could reject it.
    |> cast(attrs, [:subtitle_language], empty_values: [])
    |> validate_subtitle_language()
  end

  # "original" or a language Mydia.Metadata.LanguageCode recognizes. nil passes
  # because validate_change/3 skips it, and it means no preference.
  defp validate_download_audio_language(changeset) do
    validate_change(changeset, :audio_language, fn :audio_language, choice ->
      if choice == "original" or Mydia.Metadata.LanguageCode.known?(choice) do
        []
      else
        [audio_language: "must be \"original\" or a known language code"]
      end
    end)
  end

  # A most-preferred-first list of non-empty language codes.
  defp validate_subtitle_language(changeset) do
    case get_field(changeset, :subtitle_language) do
      nil ->
        changeset

      codes when is_list(codes) ->
        if Enum.all?(codes, &(is_binary(&1) and String.trim(&1) != "")) do
          changeset
        else
          add_error(changeset, :subtitle_language, "must contain only non-empty language codes")
        end

      _ ->
        add_error(changeset, :subtitle_language, "must be a list of language codes")
    end
  end

  defp indexer_changeset(schema, attrs) do
    schema
    |> cast(attrs, [
      :name,
      :type,
      :enabled,
      :priority,
      :base_url,
      :api_key,
      :indexer_ids,
      :categories,
      :rate_limit,
      :timeout,
      :connection_settings
    ])
    |> validate_required([:name, :type, :base_url])
    |> validate_inclusion(:type, [:prowlarr, :jackett, :newznab, :public])
    |> validate_number(:priority, greater_than: 0)
    |> validate_number(:rate_limit, greater_than: 0)
    |> validate_number(:timeout, greater_than: 0)
    |> validate_newznab_api_path()
  end

  # Mirrors IndexerConfig's Newznab handling so a bad API path in YAML or an
  # environment variable fails configuration validation instead of reaching the
  # adapter at request time.
  defp validate_newznab_api_path(changeset) do
    if get_field(changeset, :type) == :newznab do
      settings = get_field(changeset, :connection_settings) || %{}

      case NewznabEndpoint.normalize_api_path(Map.get(settings, "api_path")) do
        {:ok, api_path} ->
          put_change(changeset, :connection_settings, Map.put(settings, "api_path", api_path))

        {:error, message} ->
          add_error(changeset, :connection_settings, message)
      end
    else
      changeset
    end
  end

  defp subtitle_provider_changeset(schema, attrs) do
    schema
    |> cast(attrs, [
      :name,
      :type,
      :enabled,
      :priority,
      :username,
      :password,
      :api_key
    ])
    |> validate_required([:name, :type])
    |> validate_inclusion(:type, ["relay", "opensubtitles", "gestdown", "subdl"])
    |> validate_number(:priority, greater_than_or_equal_to: 0)
  end

  defp media_server_changeset(schema, attrs) do
    schema
    |> cast(attrs, [
      :name,
      :type,
      :enabled,
      :url,
      :token
    ])
    |> validate_required([:name, :type, :url])
    |> validate_inclusion(:type, [:jellyfin])
  end

  defp library_path_changeset(schema, attrs) do
    schema
    |> cast(attrs, [
      :path,
      :name,
      :type,
      :monitored,
      :scan_interval,
      :default_for_movies,
      :default_for_series,
      :default_for_anime,
      :is_default,
      :indexer_names
    ])
    |> validate_required([:path, :type])
    |> validate_inclusion(:type, [:movies, :series, :anime, :mixed, :music, :books, :adult])
    |> apply_is_default()
    |> coerce_mixed_library_type()
    |> coerce_removed_library_types()
    |> clamp_scan_interval()
    |> clamp_library_name()
  end

  # is_default sets the default flag matching the library's type. It runs before
  # the type coercions below, so a removed type never claims a default.
  @default_flag_for_type %{
    movies: :default_for_movies,
    series: :default_for_series,
    anime: :default_for_anime
  }

  defp apply_is_default(changeset) do
    with true <- get_field(changeset, :is_default),
         flag when not is_nil(flag) <-
           Map.get(@default_flag_for_type, get_field(changeset, :type)) do
      put_change(changeset, flag, true)
    else
      _ -> changeset
    end
  end

  # The :mixed library type was removed; an old config entry becomes a TV library.
  defp coerce_mixed_library_type(changeset) do
    if get_field(changeset, :type) == :mixed do
      Logger.warning(
        "Library path #{inspect(get_field(changeset, :path))} is configured as type :mixed, " <>
          "which Mydia no longer supports. It is being treated as a :series library."
      )

      changeset
      |> put_change(:type, :series)
      |> put_change(:default_for_movies, false)
    else
      changeset
    end
  end

  defp coerce_removed_library_types(changeset) do
    type = get_field(changeset, :type)

    if type in @removed_library_types do
      path = get_field(changeset, :path)

      Logger.warning(
        "Library path #{inspect(path)} is configured as type #{inspect(type)}, which Mydia " <>
          "no longer supports. It is being treated as an unmonitored TV library and will " <>
          "not be scanned. Leave it unmonitored: this directory holds media Mydia no longer " <>
          "indexes, and a monitored library scans for video files only, so every other " <>
          "file in it would be treated as deleted and moved to the trash store. Remove the " <>
          "entry from your configuration, or point it at video content."
      )

      changeset
      |> put_change(:type, :series)
      |> put_change(:monitored, false)
    else
      changeset
    end
  end

  # Config is loaded by Mydia.Application before the supervision tree starts, and
  # Config.Loader.load!/1 raises on an invalid changeset, so rejecting a too-small
  # scan_interval would put an upgrading instance into a boot crash loop over a
  # value that did nothing in any released version. Clamp and say so instead.
  # Applies to every config source (env, YAML, database) because they all merge
  # into this changeset.
  defp clamp_scan_interval(changeset) do
    case get_change(changeset, :scan_interval) do
      interval when is_integer(interval) and interval < @min_scan_interval ->
        Logger.warning(
          "Library path scan_interval of #{interval}s is below the #{@min_scan_interval}s minimum; using #{@min_scan_interval}s"
        )

        put_change(changeset, :scan_interval, @min_scan_interval)

      _ ->
        changeset
    end
  end

  # An over-long name would pass config loading and then be rejected by
  # LibraryPath.changeset during sync, dropping the whole library. Truncate it
  # and say so, as clamp_scan_interval/1 does.
  defp clamp_library_name(changeset) do
    case get_change(changeset, :name) do
      name when is_binary(name) and byte_size(name) > @max_library_name_length ->
        if String.length(name) > @max_library_name_length do
          Logger.warning(
            "Library name is longer than #{@max_library_name_length} characters and was truncated: #{inspect(name)}"
          )

          put_change(changeset, :name, String.slice(name, 0, @max_library_name_length))
        else
          changeset
        end

      _ ->
        changeset
    end
  end

  defp validate_oidc_config(changeset) do
    oidc_enabled = get_field(changeset, :oidc_enabled)

    if oidc_enabled do
      changeset
      |> validate_required([:oidc_client_id, :oidc_client_secret])
      |> validate_oidc_issuer()
    else
      changeset
    end
  end

  defp validate_oidc_issuer(changeset) do
    issuer = get_field(changeset, :oidc_issuer)
    discovery = get_field(changeset, :oidc_discovery_document_uri)

    if is_nil(issuer) and is_nil(discovery) do
      add_error(
        changeset,
        :oidc_issuer,
        "either oidc_issuer or oidc_discovery_document_uri must be provided when OIDC is enabled"
      )
    else
      changeset
    end
  end

  defp validate_configuration(changeset) do
    # At least one auth method must be enabled
    if changeset.valid? do
      auth = get_embed(changeset, :auth)

      if auth do
        local_enabled = Ecto.Changeset.get_field(auth, :local_enabled, false)
        oidc_enabled = Ecto.Changeset.get_field(auth, :oidc_enabled, false)

        if not local_enabled and not oidc_enabled do
          add_error(
            changeset,
            :auth,
            "at least one authentication method (local or OIDC) must be enabled"
          )
        else
          changeset
        end
      else
        changeset
      end
    else
      changeset
    end
  end

  @doc """
  Returns the default configuration as a map.
  """
  def defaults do
    # Initialize with all embedded schemas set to their defaults. Every
    # embeds_many list already defaults to [] in the struct.
    base_config = %__MODULE__{
      server: %__MODULE__.Server{},
      database: %__MODULE__.Database{},
      auth: %__MODULE__.Auth{},
      media: %__MODULE__.Media{},
      metadata: %__MODULE__.Metadata{},
      downloads: %__MODULE__.Downloads{},
      logging: %__MODULE__.Logging{},
      oban: %__MODULE__.Oban{},
      proxy: %__MODULE__.Proxy{}
    }

    # Run through changeset to apply defaults from field definitions
    changeset = changeset(base_config, %{})

    if changeset.valid?, do: Ecto.Changeset.apply_changes(changeset), else: base_config
  end
end
