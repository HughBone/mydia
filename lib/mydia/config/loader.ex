defmodule Mydia.Config.Loader do
  @moduledoc """
  Loads and merges configuration from multiple sources with precedence:
  Environment Variables > Database/UI Settings > YAML File > Schema Defaults

  The configuration system supports four layers:
  1. **Schema Defaults** - Default values defined in `Mydia.Config.Schema`
  2. **YAML File** - Configuration from config/config.yml (overrides defaults)
  3. **Database/UI Settings** - Runtime configuration from admin UI (overrides YAML)
  4. **Environment Variables** - Deployment-specific config (overrides everything)

  Validates the final configuration using the schema.
  """

  alias Mydia.Config.Schema
  alias Mydia.Settings

  require Logger

  @default_sources [:yaml, :database, :env]

  @doc """
  Loads configuration from all sources and returns validated config.

  ## Options
    - `:config_file` - Path to YAML config file (default: "config/config.yml")
    - `:sources` - Which layers to merge. Defaults to yaml, database and env.
      An omitted layer contributes an empty map rather than failing.

  `Mydia.Application.start/2` passes `sources: [:yaml, :env]` because it runs
  before `Mydia.Repo` is in the supervision tree. `Mydia.Config.Bootstrap`
  re-merges the full list once the Repo and the migrator have run.

  Returns `{:ok, config}` or `{:error, errors}`.
  """
  def load(opts \\ []) do
    config_file = Keyword.get(opts, :config_file, default_config_path())
    sources = Keyword.get(opts, :sources, @default_sources)

    with {:ok, yaml_config} <- maybe_load_yaml(config_file, sources),
         {:ok, db_config} <- maybe_load_database_config(sources),
         env_config <- maybe_load_env(sources),
         merged <- merge_all_configs(yaml_config, db_config, env_config),
         normalized <- normalize_legacy_indexer_types(merged),
         cleaned <- drop_plex_media_servers(normalized) do
      validate(cleaned)
    end
  end

  defp maybe_load_yaml(config_file, sources) do
    if :yaml in sources, do: load_yaml(config_file), else: {:ok, %{}}
  end

  defp maybe_load_database_config(sources) do
    if :database in sources, do: load_database_config(), else: {:ok, %{}}
  end

  defp maybe_load_env(sources) do
    if :env in sources, do: load_env(), else: %{}
  end

  @doc """
  Loads configuration and raises on error.
  """
  def load!(opts \\ []) do
    case load(opts) do
      {:ok, config} ->
        config

      {:error, %Ecto.Changeset{} = changeset} ->
        errors = format_errors(changeset)

        raise """
        Configuration validation failed:
        #{errors}
        """

      {:error, reason} ->
        raise "Configuration loading failed: #{inspect(reason)}"
    end
  end

  @doc """
  Reloads configuration from all sources and refreshes the cached runtime config
  in the application environment.

  Use after persisting database-backed settings so the change takes effect
  without an application restart. Returns `{:ok, config}` on success or
  `{:error, reason}` when the merged configuration fails validation; on error the
  previously cached config is left untouched.

  A successful reload is broadcast (`Mydia.Config.Broadcast`).
  """
  @spec reload(keyword()) :: {:ok, Mydia.Config.Schema.t()} | {:error, term()}
  def reload(opts \\ []) do
    case load(opts) do
      {:ok, config} ->
        Application.put_env(:mydia, :runtime_config, config)
        Mydia.Net.Proxy.refresh(config)
        Mydia.Config.Broadcast.reloaded(Keyword.get(opts, :pubsub, Mydia.PubSub), config)
        {:ok, config}

      error ->
        error
    end
  end

  ## Private Functions

  defp default_config_path do
    Path.join([:code.priv_dir(:mydia) |> to_string(), "..", "config", "config.yml"])
    |> Path.expand()
  end

  defp load_yaml(path) do
    if File.exists?(path) do
      case YamlElixir.read_from_file(path) do
        {:ok, nil} ->
          # Empty YAML file
          {:ok, %{}}

        {:ok, data} when is_map(data) ->
          # normalize_yaml_keys/1 runs first: it downcases and atomizes every
          # key, so the shim below reads :streaming and :downloads, matching
          # the atom keys every other YAML consumer sees.
          {:ok, data |> normalize_yaml_keys() |> migrate_legacy_subtitle_language()}

        {:ok, _other} ->
          {:error, "YAML file must contain a map at the root level"}

        {:error, reason} ->
          {:error, "Failed to parse YAML file: #{inspect(reason)}"}
      end
    else
      # No config file is OK, just use defaults
      {:ok, %{}}
    end
  end

  defp normalize_yaml_keys(map) when is_map(map) do
    map
    |> Enum.map(fn {key, value} ->
      normalized_key =
        key
        |> to_string()
        |> String.downcase()
        |> String.to_atom()

      normalized_value =
        cond do
          # `connection_settings` is a free-form, string-keyed map consumed
          # directly by download client adapters (e.g.
          # connection_settings["provider"], ["watch_folder"]). Keep its keys
          # as strings instead of atomizing them, or validation and adapters
          # that look up string keys would never find them.
          normalized_key == :connection_settings and is_map(value) ->
            stringify_keys(value)

          is_map(value) ->
            normalize_yaml_keys(value)

          is_list(value) ->
            Enum.map(value, &normalize_yaml_value/1)

          true ->
            value
        end

      {normalized_key, normalized_value}
    end)
    |> Enum.into(%{})
  end

  defp normalize_yaml_value(value) when is_map(value), do: normalize_yaml_keys(value)
  defp normalize_yaml_value(value), do: value

  # Keys are downcased to match `normalize_yaml_keys/1` (which lowercases every
  # other YAML key) and the lowercase string keys the download client adapters
  # look up, e.g. connection_settings["provider"], ["watch_folder"]. Without this
  # a YAML key like `Provider:` would survive as "Provider" and never match.
  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {key |> to_string() |> String.downcase(), value} end)
  end

  # A YAML file written before this key moved has streaming.subtitle_language
  # meaning acquisition, which is the only meaning it has ever had. Move it,
  # so an operator who has not edited their file keeps the subtitle languages
  # they asked for instead of silently losing them. The rest of the
  # `streaming:` section configured the removed player and is ignored.
  defp migrate_legacy_subtitle_language(%{streaming: streaming} = yaml) when is_map(streaming) do
    downloads = Map.get(yaml, :downloads, %{})
    legacy = Map.get(streaming, :subtitle_language)

    if is_map(downloads) and is_list(legacy) and
         not Map.has_key?(downloads, :subtitle_language) do
      require Logger

      Logger.warning(
        "config: streaming.subtitle_language was read as downloads.subtitle_language. " <>
          "Rename it in your YAML to silence this."
      )

      Map.put(yaml, :downloads, Map.put(downloads, :subtitle_language, legacy))
    else
      yaml
    end
  end

  defp migrate_legacy_subtitle_language(other), do: other

  defp load_database_config do
    # Returns {:ok, %{}} if database is unavailable (e.g., during initial setup)
    Settings.load_database_config()
  end

  defp load_env do
    %{
      server: load_server_env(),
      database: load_database_env(),
      auth: load_auth_env(),
      media: load_media_env(),
      metadata: Mydia.Config.Env.MetadataEnv.load(),
      ui: Mydia.Config.Env.UiEnv.load(),
      downloads: load_downloads_env(),
      upgrades: load_upgrades_env(),
      logging: load_logging_env(),
      oban: load_oban_env(),
      proxy: Mydia.Config.Env.ProxyEnv.load(),
      built_in_torrent: Mydia.Config.Env.BuiltInTorrentEnv.load(),
      download_clients: Mydia.Config.Loader.DownloadClientEnv.load(),
      indexers: load_indexers_env(),
      media_servers: load_media_servers_env(),
      library_paths: load_library_paths_env(),
      path_mappings: load_path_mappings_env(),
      tracker_rules: Mydia.Config.Env.TrackerRulesEnv.load()
    }
    |> remove_empty_maps()
  end

  defp load_server_env do
    %{}
    |> put_if_present(:port, System.get_env("PORT"), &parse_integer/1)
    |> put_if_present(:host, System.get_env("HOST"))
    |> put_if_present(:url_scheme, System.get_env("URL_SCHEME"))
    # URL_HOST takes precedence over PHX_HOST, so put PHX_HOST first
    |> put_if_present(:url_host, System.get_env("PHX_HOST"))
    |> put_if_present(:url_host, System.get_env("URL_HOST"))
    |> put_if_present(:secret_key_base, System.get_env("SECRET_KEY_BASE"))
    |> put_if_present(:guardian_secret_key, System.get_env("GUARDIAN_SECRET_KEY"))
  end

  defp load_database_env do
    %{}
    |> put_if_present(:path, System.get_env("DATABASE_PATH"))
    |> put_if_present(:pool_size, System.get_env("POOL_SIZE"), &parse_integer/1)
  end

  defp load_auth_env do
    %{}
    |> put_if_present(:local_enabled, System.get_env("LOCAL_AUTH_ENABLED"), &parse_boolean/1)
    |> put_if_present(:oidc_enabled, System.get_env("OIDC_ENABLED"), &parse_boolean/1)
    |> put_if_present(:oidc_issuer, System.get_env("OIDC_ISSUER"))
    |> put_if_present(
      :oidc_discovery_document_uri,
      System.get_env("OIDC_DISCOVERY_DOCUMENT_URI")
    )
    |> put_if_present(:oidc_client_id, System.get_env("OIDC_CLIENT_ID"))
    |> put_if_present(:oidc_client_secret, System.get_env("OIDC_CLIENT_SECRET"))
    |> put_if_present(:oidc_redirect_uri, System.get_env("OIDC_REDIRECT_URI"))
    |> put_if_present(:oidc_scopes, System.get_env("OIDC_SCOPES"))
    |> put_if_present(:oidc_link_by_email, System.get_env("OIDC_LINK_BY_EMAIL"), &parse_boolean/1)
    |> put_if_present(:jwt_ttl_days, System.get_env("JWT_TTL_DAYS"), &parse_integer/1)
    |> put_if_present(:jwt_allowed_drift, System.get_env("JWT_ALLOWED_DRIFT"), &parse_integer/1)
  end

  defp load_media_env do
    %{}
    |> put_if_present(:movies_path, System.get_env("MOVIES_PATH"))
    |> put_if_present(:tv_path, System.get_env("TV_PATH"))
    |> put_if_present(
      :movies_auto_organize,
      System.get_env("MOVIES_AUTO_ORGANIZE"),
      &parse_boolean/1
    )
    |> put_if_present(:tv_auto_organize, System.get_env("TV_AUTO_ORGANIZE"), &parse_boolean/1)
    |> put_if_present(:auto_search_on_add, System.get_env("AUTO_SEARCH_ON_ADD"), &parse_boolean/1)
    |> put_if_present(:monitor_by_default, System.get_env("MONITOR_BY_DEFAULT"), &parse_boolean/1)
    |> put_if_present(
      :default_season_monitoring,
      System.get_env("DEFAULT_SEASON_MONITORING"),
      &{:ok, String.downcase(&1)}
    )
    |> put_if_present(
      :trash_retention_days,
      System.get_env("TRASH_RETENTION_DAYS"),
      &parse_integer/1
    )
  end

  defp load_downloads_env do
    %{}
    |> put_if_present(
      :monitor_interval_minutes,
      System.get_env("DOWNLOAD_MONITOR_INTERVAL_MINUTES"),
      &parse_integer/1
    )
    |> put_if_present(
      :min_seeders,
      System.get_env("AUTO_SEARCH_MIN_SEEDERS"),
      &parse_integer/1
    )
    |> put_if_present(:audio_language, System.get_env("DOWNLOAD_AUDIO_LANGUAGE"))
    |> put_if_present(
      :subtitle_language,
      # DOWNLOAD_SUBTITLE_LANGUAGE is the name that matches
      # DOWNLOAD_AUDIO_LANGUAGE. SUBTITLE_LANGUAGE is the name this setting
      # shipped under while it lived in the streaming section, and it keeps
      # working: its meaning has not changed, only where the key lives.
      System.get_env("DOWNLOAD_SUBTITLE_LANGUAGE") || System.get_env("SUBTITLE_LANGUAGE"),
      &parse_string_list/1
    )
  end

  defp load_upgrades_env do
    %{}
    |> put_if_present(:sweep_enabled, System.get_env("UPGRADE_SWEEP_ENABLED"), &parse_boolean/1)
    |> put_if_present(
      :sweep_batch_size,
      System.get_env("UPGRADE_SWEEP_BATCH_SIZE"),
      &parse_integer/1
    )
  end

  defp load_logging_env do
    %{}
    |> put_if_present(:level, System.get_env("LOG_LEVEL"))
  end

  defp load_oban_env do
    %{}
    |> put_if_present(:poll_interval, System.get_env("OBAN_POLL_INTERVAL"), &parse_integer/1)
    |> put_if_present(:max_age_days, System.get_env("OBAN_MAX_AGE_DAYS"), &parse_integer/1)
  end

  defp load_indexers_env do
    # Support environment variables for indexers in the format:
    # INDEXER_<N>_NAME, INDEXER_<N>_TYPE, etc.
    # where N is 1, 2, 3, etc.
    env_vars = System.get_env()

    # Find all indexer indices by looking for *_NAME vars
    indices =
      env_vars
      |> Enum.filter(fn {key, _value} ->
        String.starts_with?(key, "INDEXER_") and String.ends_with?(key, "_NAME")
      end)
      |> Enum.map(fn {key, _value} ->
        key
        |> String.replace_prefix("INDEXER_", "")
        |> String.replace_suffix("_NAME", "")
      end)
      |> Enum.uniq()

    # Load each indexer config
    Enum.map(indices, fn index ->
      prefix = "INDEXER_#{index}_"

      %{}
      |> put_if_present(:name, System.get_env("#{prefix}NAME"))
      |> put_if_present(:type, System.get_env("#{prefix}TYPE"), &parse_atom/1)
      |> put_if_present(:enabled, System.get_env("#{prefix}ENABLED"), &parse_boolean/1)
      |> put_if_present(:priority, System.get_env("#{prefix}PRIORITY"), &parse_integer/1)
      |> put_if_present(:base_url, System.get_env("#{prefix}BASE_URL"))
      |> put_if_present(:api_key, System.get_env("#{prefix}API_KEY"))
      |> put_if_present(
        :indexer_ids,
        System.get_env("#{prefix}INDEXER_IDS"),
        &parse_string_list/1
      )
      |> put_if_present(:categories, System.get_env("#{prefix}CATEGORIES"), &parse_string_list/1)
      |> put_if_present(:rate_limit, System.get_env("#{prefix}RATE_LIMIT"), &parse_integer/1)
      |> put_if_present(:timeout, System.get_env("#{prefix}TIMEOUT"), &parse_integer/1)
      |> put_if_present(
        :connection_settings,
        System.get_env("#{prefix}API_PATH"),
        fn value -> {:ok, %{"api_path" => value}} end
      )
    end)
    |> Enum.reject(&(&1 == %{}))
  end

  # Plex media servers (MEDIA_SERVER_<N>_TYPE=plex / `media_servers:` type plex)
  # are no longer supported. They are dropped with a warning rather than
  # failing validation, so an old config still boots.
  defp drop_plex_media_servers(%{media_servers: servers} = config) when is_list(servers) do
    {plex, others} = Enum.split_with(servers, &(to_string(Map.get(&1, :type)) == "plex"))

    if plex != [] do
      warn_once(
        :removed_plex,
        "Ignoring Plex media servers (#{Enum.map_join(plex, ", ", &Map.get(&1, :name))}): " <>
          "Plex is no longer supported."
      )
    end

    Map.put(config, :media_servers, others)
  end

  defp drop_plex_media_servers(config), do: config

  # The config is reloaded after every DB save, so a boot-level warning is
  # logged on the first load of a boot only.
  defp warn_once(tag, message) do
    key = {__MODULE__, :warned, tag}

    if not :persistent_term.get(key, false) do
      :persistent_term.put(key, true)
      Logger.warning(message)
    end
  end

  defp load_media_servers_env do
    # Support environment variables for media servers in the format:
    # MEDIA_SERVER_<N>_NAME, MEDIA_SERVER_<N>_TYPE, etc.
    env_vars = System.get_env()

    indices =
      env_vars
      |> Enum.filter(fn {key, _value} ->
        String.starts_with?(key, "MEDIA_SERVER_") and String.ends_with?(key, "_NAME")
      end)
      |> Enum.map(fn {key, _value} ->
        key
        |> String.replace_prefix("MEDIA_SERVER_", "")
        |> String.replace_suffix("_NAME", "")
      end)
      |> Enum.uniq()

    Enum.map(indices, fn index ->
      prefix = "MEDIA_SERVER_#{index}_"

      %{}
      |> put_if_present(:name, System.get_env("#{prefix}NAME"))
      |> put_if_present(:type, System.get_env("#{prefix}TYPE"), &parse_atom/1)
      |> put_if_present(:enabled, System.get_env("#{prefix}ENABLED"), &parse_boolean/1)
      |> put_if_present(:url, System.get_env("#{prefix}URL"))
      |> put_if_present(:token, System.get_env("#{prefix}TOKEN"))
    end)
    |> Enum.reject(&(&1 == %{}))
  end

  defp load_library_paths_env do
    # Support environment variables for library paths in the format:
    # LIBRARY_PATH_<N>_PATH, LIBRARY_PATH_<N>_TYPE, etc.
    # where N is 1, 2, 3, etc.
    env_vars = System.get_env()

    # Find all library path indices by looking for *_PATH vars
    indices =
      env_vars
      |> Enum.filter(fn {key, _value} ->
        String.starts_with?(key, "LIBRARY_PATH_") and String.ends_with?(key, "_PATH")
      end)
      |> Enum.map(fn {key, _value} ->
        key
        |> String.replace_prefix("LIBRARY_PATH_", "")
        |> String.replace_suffix("_PATH", "")
      end)
      |> Enum.uniq()

    # Load each library path config
    Enum.map(indices, fn index ->
      prefix = "LIBRARY_PATH_#{index}_"

      %{}
      |> put_if_present(:path, System.get_env("#{prefix}PATH"))
      |> put_if_present(:name, System.get_env("#{prefix}NAME"))
      |> put_if_present(:type, System.get_env("#{prefix}TYPE"), &parse_atom/1)
      |> put_if_present(:monitored, System.get_env("#{prefix}MONITORED"), &parse_boolean/1)
      |> put_if_present(
        :scan_interval,
        System.get_env("#{prefix}SCAN_INTERVAL"),
        &parse_integer/1
      )
      |> put_if_present(
        :auto_organize,
        System.get_env("#{prefix}AUTO_ORGANIZE"),
        &parse_boolean/1
      )
      |> put_if_present(
        :category_paths,
        System.get_env("#{prefix}CATEGORY_PATHS"),
        &parse_json/1
      )
      |> put_if_present(
        :default_for_movies,
        System.get_env("#{prefix}DEFAULT_FOR_MOVIES"),
        &parse_boolean/1
      )
      |> put_if_present(
        :default_for_series,
        System.get_env("#{prefix}DEFAULT_FOR_SERIES"),
        &parse_boolean/1
      )
    end)
    |> Enum.reject(&(&1 == %{}))
  end

  defp load_path_mappings_env do
    # PATH_MAPPING_<N>_REMOTE and PATH_MAPPING_<N>_LOCAL, where N is 1, 2, 3, etc.
    env_vars = System.get_env()

    # Find all path mapping indices by looking for *_REMOTE vars
    indices =
      env_vars
      |> Enum.filter(fn {key, _value} ->
        String.starts_with?(key, "PATH_MAPPING_") and String.ends_with?(key, "_REMOTE")
      end)
      |> Enum.map(fn {key, _value} ->
        key
        |> String.replace_prefix("PATH_MAPPING_", "")
        |> String.replace_suffix("_REMOTE", "")
      end)
      |> Enum.uniq()

    Enum.map(indices, fn index ->
      prefix = "PATH_MAPPING_#{index}_"

      %{}
      |> put_if_present(:remote_prefix, System.get_env("#{prefix}REMOTE"))
      |> put_if_present(:local_prefix, System.get_env("#{prefix}LOCAL"))
    end)
    |> Enum.reject(&(&1 == %{}))
  end

  # Shared with Mydia.Config.Loader.DownloadClientEnv.
  @doc false
  def put_if_present(map, _key, nil, _parser), do: map
  def put_if_present(map, _key, "", _parser), do: map

  def put_if_present(map, key, value, parser) when is_function(parser, 1) do
    case parser.(value) do
      {:ok, parsed} -> Map.put(map, key, parsed)
      :error -> map
    end
  end

  @doc false
  def put_if_present(map, _key, nil), do: map
  def put_if_present(map, _key, ""), do: map
  def put_if_present(map, key, value), do: Map.put(map, key, value)

  @doc false
  def parse_integer(value) when is_integer(value), do: {:ok, value}

  def parse_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> {:ok, int}
      _ -> :error
    end
  end

  def parse_integer(_), do: :error

  @doc false
  def parse_boolean(value) when is_boolean(value), do: {:ok, value}
  def parse_boolean("true"), do: {:ok, true}
  def parse_boolean("false"), do: {:ok, false}
  def parse_boolean("1"), do: {:ok, true}
  def parse_boolean("0"), do: {:ok, false}
  def parse_boolean(_), do: :error

  defp parse_json(value) when is_map(value), do: {:ok, value}

  defp parse_json(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, parsed} when is_map(parsed) -> {:ok, parsed}
      _ -> :error
    end
  end

  defp parse_json(_), do: :error

  @doc false
  def parse_atom(value) when is_atom(value), do: {:ok, value}

  def parse_atom(value) when is_binary(value) do
    try do
      {:ok, String.to_existing_atom(value)}
    rescue
      ArgumentError -> {:ok, String.to_atom(value)}
    end
  end

  def parse_atom(_), do: :error

  # A dedicated fixed-enum parser. parse_atom/1 must not be reused here: it
  # rescues into String.to_atom/1, which mints atoms from environment input.
  #
  defp parse_string_list(value) when is_list(value), do: {:ok, value}

  defp parse_string_list(value) when is_binary(value) do
    # Parse comma-separated string lists
    list =
      value
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    {:ok, list}
  end

  defp parse_string_list(_), do: :error

  defp merge_all_configs(yaml_config, db_config, env_config) do
    # Merge in order: yaml → db → env (each layer overrides the previous)
    yaml_config
    |> deep_merge(db_config)
    |> deep_merge(env_config)
  end

  # `nzbhydra2` was the only Newznab-compatible type before the adapter was
  # generalized. YAML, environment variables, and rows written before the
  # rename carry it, so map it to the canonical `:newznab` at this single
  # boundary rather than teaching the schema and adapter registry about it.
  defp normalize_legacy_indexer_types(%{indexers: indexers} = config) when is_list(indexers) do
    normalized =
      Enum.map(indexers, fn indexer ->
        if Map.get(indexer, :type) in [:nzbhydra2, "nzbhydra2"] do
          Map.put(indexer, :type, :newznab)
        else
          indexer
        end
      end)

    Map.put(config, :indexers, normalized)
  end

  defp normalize_legacy_indexer_types(config), do: config

  defp deep_merge(left, right) when is_map(left) and is_map(right) do
    Map.merge(left, right, fn key, left_val, right_val ->
      cond do
        # For service-config lists, merge (env entries are appended)
        key in [
          :download_clients,
          :indexers,
          :media_servers,
          :library_paths,
          :path_mappings,
          :tracker_rules
        ] and
          is_list(left_val) and
            is_list(right_val) ->
          left_val ++ right_val

        # For nested maps, merge recursively
        is_map(left_val) and is_map(right_val) ->
          deep_merge(left_val, right_val)

        # Otherwise, right (env) takes precedence
        true ->
          right_val
      end
    end)
  end

  defp deep_merge(_left, right), do: right

  defp remove_empty_maps(map) when is_map(map) do
    map
    |> Enum.map(fn {key, value} ->
      {key, if(is_map(value), do: remove_empty_maps(value), else: value)}
    end)
    |> Enum.reject(fn {_key, value} -> value == %{} end)
    |> Enum.into(%{})
  end

  defp validate(config) do
    case Schema.changeset(Schema.defaults(), config) do
      %Ecto.Changeset{valid?: true} = changeset ->
        {:ok, Ecto.Changeset.apply_changes(changeset)}

      %Ecto.Changeset{valid?: false} = changeset ->
        {:error, changeset}
    end
  end

  defp format_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> format_error_map()
  end

  defp format_error_map(errors, prefix \\ "") do
    Enum.map_join(errors, "\n", fn {key, value} ->
      current_key = if prefix == "", do: "#{key}", else: "#{prefix}.#{key}"

      cond do
        is_map(value) ->
          format_error_map(value, current_key)

        is_list(value) ->
          Enum.map_join(value, "\n", fn error ->
            error_str = if is_map(error), do: inspect(error), else: to_string(error)
            "  - #{current_key}: #{error_str}"
          end)

        true ->
          "  - #{current_key}: #{value}"
      end
    end)
  end
end
