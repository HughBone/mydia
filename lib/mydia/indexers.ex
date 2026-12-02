defmodule Mydia.Indexers do
  @moduledoc """
  The Indexers context handles indexer and search provider operations.

  This module provides the main API for searching across configured indexers,
  managing indexer configurations, and registering indexer adapters.

  ## Adapter Registration

  Indexer adapters must be registered before they can be used. Registration
  happens automatically at application startup via `register_adapters/0`.

  ## Searching

  To search across all configured indexers:

      Mydia.Indexers.search_all("Ubuntu 22.04", min_seeders: 5)

  To search a specific indexer:

      config = Mydia.Settings.get_indexer_config!(id)
      Mydia.Indexers.search(config, "Ubuntu 22.04")
  """

  require Logger
  alias Mydia.Indexers.Adapter
  alias Mydia.Indexers.SearchResult
  alias Mydia.Indexers.{ResultDedup, SearchGate, TrackerLimits, TrackerSightings}
  alias Mydia.Indexers.SearchStats
  alias Mydia.Indexers.ReleaseRanker
  alias Mydia.Indexers.Structs.IndexerProgress
  alias Mydia.Indexers.Structs.PausedIndexer
  alias Mydia.Indexers.Structs.SelectableIndexer
  alias Mydia.Settings

  @doc """
  Registers all known indexer adapters with the registry.

  This function is called automatically during application startup.
  Adapters must be registered before they can be used.

  ## Registered Adapters

  Currently supported adapters:
    - `:prowlarr` - Prowlarr indexer aggregator
    - `:jackett` - Jackett indexer proxy
    - `:newznab` - Generic Newznab Usenet indexer (including NZBHydra2)
  """
  @spec register_adapters() :: :ok
  def register_adapters do
    Logger.info("Registering indexer adapters...")

    # Register adapters
    Adapter.Registry.register(:prowlarr, Mydia.Indexers.Adapter.Prowlarr)
    Adapter.Registry.register(:jackett, Mydia.Indexers.Adapter.Jackett)
    Adapter.Registry.register(:newznab, Mydia.Indexers.Adapter.Newznab)

    Logger.info("Indexer adapter registration complete")
    :ok
  end

  @doc """
  Searches a specific indexer with the given query.

  ## Parameters
    - `config` - Indexer configuration map or IndexerConfig struct
    - `query` - Search query string
    - `opts` - Search options (see `Mydia.Indexers.Adapter` for available options)

  ## Examples

      iex> config = %{type: :prowlarr, base_url: "http://localhost:9696", api_key: "..."}
      iex> Mydia.Indexers.search(config, "Ubuntu")
      {:ok, [%SearchResult{}, ...]}
  """
  @spec search(Settings.IndexerConfig.t() | map(), binary(), keyword()) ::
          {:ok, [SearchResult.t()]} | {:error, Adapter.Error.t()}
  def search(config, query, opts \\ [])

  # Prowlarr runs its own backoff for the trackers behind it, so Mydia never
  # gates or cools it down (README, "Rate limits and cooldown").
  # Its 429s are still labelled `:tracker`, without starting a cooldown. A
  # tracker rule's daily search cap still applies to it by name.
  def search(%Settings.IndexerConfig{type: :prowlarr} = config, query, opts) do
    config
    |> TrackerLimits.guard_query(fn ->
      config |> indexer_config_to_adapter_config() |> search(query, opts)
    end)
    |> SearchGate.tag_tracker_rate_limit()
  end

  def search(%Settings.IndexerConfig{} = config, query, opts) do
    SearchGate.run(config, fn ->
      search(indexer_config_to_adapter_config(config), query, opts)
    end)
  end

  def search(%{type: type, id: id, rate_limit: _} = config, query, opts)
      when is_atom(type) and type != :prowlarr and is_binary(id) do
    SearchGate.run(config, fn ->
      with {:ok, adapter} <- Adapter.Registry.get_adapter(type) do
        adapter.search(config, query, opts)
      end
    end)
  end

  def search(%{type: type} = config, query, opts) when is_atom(type) do
    with {:ok, adapter} <- Adapter.Registry.get_adapter(type) do
      adapter.search(config, query, opts)
    end
  end

  @doc """
  Searches all enabled indexers configured in the system.

  Results from all indexers are returned in a single list, deduplicated,
  and ranked by quality score and seeders.

  This function executes searches concurrently using Task.async_stream with
  configurable timeouts per indexer. Performance metrics are logged for each
  indexer, and individual failures don't block other results.

  ## Parameters
    - `query` - Search query string
    - `opts` - Search options:
      - `:min_seeders` - Minimum seeder count filter (default: 0)
      - `:max_results` - Maximum number of results to return (default: 100)
      - `:deduplicate` - Whether to deduplicate results (default: true)
      - `:categories` - List of Torznab category IDs to filter by (default: [])
        Use `Mydia.Indexers.CategoryMapping.categories_for_type/1` to get categories
        for a library type (e.g., `:movies`, `:series`, `:anime`)
      - `:indexer_ids` - List of indexer config IDs to search (default: all enabled)
        When provided, only the specified indexers will be searched.
      - `:indexer_selection` - A library's indexer selection
        (`Mydia.Settings.LibraryPath.indexer_selection`, see
        `library_search_opts/1`). A non-empty map limits the search to the
        configs it names, and narrows a Prowlarr config to the Prowlarr
        indexer ids listed for it. Empty or absent searches every enabled
        indexer.
      - `:report_paused` - Fill `IndexerProgress.paused` for Prowlarr configs
        by reading Prowlarr's indexer status after each search (default: false).
        Manual search only; automatic search never pays for the extra request.
      - `:max_concurrency` - Maximum indexers searched at once (default: every
        selected indexer, capped at 16). Falls back to the `:indexer_search`
        application config, then the default.
      - `:deadline_ms` - Milliseconds before a single indexer's search is
        killed and reported as timed out (default: 120_000). Falls back to
        the `:indexer_search` application config, then the default.
      - `:on_start` - `([IndexerProgress.t()] -> any())` called once, before
        any request is made, with one `:pending` entry per indexer to be
        searched. Defaults to a no-op.
      - `:on_indexer_result` - `(IndexerProgress.t() -> any())` called once
        per indexer as it settles (`:ok`, `:error`, or `:timeout`), in
        completion order rather than input order. Runs in the caller's
        process, so a manual-search LiveView can `send/2` to itself from
        this callback without extra synchronization. Defaults to a no-op.
      - `:skip_capped_trackers` - drop results from trackers at their daily
        grab cap (`TrackerLimits.drop_capped/2`). Set for background searches.

  ## Examples

      iex> Mydia.Indexers.search_all("Ubuntu 22.04")
      {:ok, [%SearchResult{indexer: "Prowlarr", ...}, ...]}

      iex> Mydia.Indexers.search_all("Ubuntu", min_seeders: 10, max_results: 50)
      {:ok, [%SearchResult{}, ...]}

      iex> alias Mydia.Indexers.CategoryMapping
      iex> categories = CategoryMapping.categories_for_type(:movies)
      iex> Mydia.Indexers.search_all("Arrival", categories: categories)
      {:ok, [%SearchResult{}, ...]}

      iex> Mydia.Indexers.search_all("Ubuntu", indexer_ids: ["abc-123", "def-456"])
      {:ok, [%SearchResult{}, ...]}
  """
  @spec search_all(binary(), keyword()) ::
          {:ok,
           %{
             results: [SearchResult.t()],
             indexer_errors: [%{indexer: String.t(), error: String.t(), error_type: atom()}],
             indexers_searched: non_neg_integer()
           }}
  def search_all(query, opts \\ []) do
    indexer_ids = Keyword.get(opts, :indexer_ids)
    on_start = Keyword.get(opts, :on_start, fn _pending -> :ok end)
    on_indexer_result = Keyword.get(opts, :on_indexer_result, fn _progress -> :ok end)

    enabled_indexers = Enum.filter(Settings.list_indexer_configs(), & &1.enabled)

    all_indexers =
      if indexer_ids do
        indexer_id_set = MapSet.new(indexer_ids)
        Enum.filter(enabled_indexers, &MapSet.member?(indexer_id_set, &1.id))
      else
        enabled_indexers
      end
      |> apply_indexer_selection(Keyword.get(opts, :indexer_selection))

    if all_indexers == [] do
      Logger.info("No enabled indexers found for query: #{query}")
      {:ok, %{results: [], indexer_errors: [], indexers_searched: 0}}
    else
      start_time = System.monotonic_time(:millisecond)
      total = length(all_indexers)

      on_start.(
        Enum.map(all_indexers, fn config ->
          %IndexerProgress{
            indexer: indexer_display_name(config),
            indexer_id: Map.get(config, :id),
            status: :pending,
            total: total
          }
        end)
      )

      {all_results, indexer_errors, _completed} =
        all_indexers
        |> Task.async_stream(
          fn config -> search_with_metrics(config, query, opts) end,
          timeout: search_deadline_ms(opts),
          max_concurrency: get_search_concurrency(total, opts),
          on_timeout: :kill_task,
          zip_input_on_exit: true,
          ordered: false
        )
        |> Enum.reduce({[], [], 0}, fn
          {:ok, {metrics, results}}, {acc_results, acc_errors, completed} ->
            completed = completed + 1

            on_indexer_result.(%IndexerProgress{
              indexer: metrics.indexer,
              indexer_id: metrics.indexer_id,
              status: if(metrics.success, do: :ok, else: :error),
              results: results,
              result_count: length(results),
              error: metrics.error,
              duration_ms: metrics.duration_ms,
              paused: metrics.paused,
              completed: completed,
              total: total
            })

            if metrics.success do
              {results ++ acc_results, acc_errors, completed}
            else
              error = %{
                indexer: metrics.indexer,
                error: metrics.error,
                error_type: metrics.error_type
              }

              {acc_results, [error | acc_errors], completed}
            end

          # zip_input_on_exit: true puts the input config in the exit tuple.
          # Without it Task.async_stream never says which element died, which is
          # why this branch used to report "unknown".
          {:exit, {config, reason}}, {acc_results, acc_errors, completed} ->
            completed = completed + 1
            name = indexer_display_name(config)
            message = format_exit_reason(reason)

            SearchStats.Telemetry.emit(config,
              kind: :search,
              outcome: if(reason == :timeout, do: :deadline, else: :crashed),
              # The task's own start is gone with it; every task starts with
              # the fan-out, so the search's elapsed time stands in.
              duration_ms: System.monotonic_time(:millisecond) - start_time,
              error_message: message
            )

            Logger.error("Indexer search failed for #{name}: #{inspect(reason)}")

            on_indexer_result.(%IndexerProgress{
              indexer: name,
              indexer_id: Map.get(config, :id),
              status: if(reason == :timeout, do: :timeout, else: :error),
              result_count: 0,
              error: message,
              completed: completed,
              total: total
            })

            error = %{indexer: name, error: message, error_type: exit_error_type(reason)}
            {acc_results, [error | acc_errors], completed}
        end)

      results =
        all_results
        |> tap(&TrackerSightings.record/1)
        |> TrackerLimits.drop_capped(opts)
        |> rank_and_dedupe(query, opts)

      total_time = System.monotonic_time(:millisecond) - start_time

      Logger.info(
        "Search completed: query=#{query}, indexers=#{total}, " <>
          "results=#{length(results)}, " <>
          "errors=#{length(indexer_errors)}, time=#{total_time}ms"
      )

      {:ok,
       %{
         results: results,
         indexer_errors: Enum.reverse(indexer_errors),
         indexers_searched: total
       }}
    end
  end

  @doc "See `Mydia.Indexers.SearchGate.deferred_by_rate_limits?/1`."
  defdelegate deferred_by_rate_limits?(result), to: SearchGate

  defp exit_error_type(:timeout), do: :deadline
  defp exit_error_type(_reason), do: :crashed

  @doc """
  Filters, deduplicates and ranks a raw result set.

  Extracted from `search_all/2` so the manual-search LiveViews can re-rank an
  accumulating result set as each indexer reports, without reimplementing
  ranking in the web layer.

  ## Options

    - `:min_seeders` - drop torrents below this seeder count (default: 0).
      NZB results have nil seeders and are always kept.
    - `:max_results` - truncate to this many results (default: 100)
    - `:deduplicate` - merge duplicate releases (default: true)
  """
  @spec rank_and_dedupe([SearchResult.t()], binary(), keyword()) :: [SearchResult.t()]
  def rank_and_dedupe(results, query, opts \\ []) do
    min_seeders = Keyword.get(opts, :min_seeders, 0)
    max_results = Keyword.get(opts, :max_results, 100)
    should_deduplicate = Keyword.get(opts, :deduplicate, true)

    results
    |> filter_by_seeders(min_seeders)
    |> then(fn results ->
      if should_deduplicate, do: ResultDedup.deduplicate(results), else: results
    end)
    |> rank_results(query, min_seeders)
    |> Enum.take(max_results)
  end

  @doc """
  Search options for unattended background jobs.

  Background searches run repeatedly across a whole library, so they stay
  throttled to avoid indexer bans. Manual searches deliberately do not use
  this: they fan out fully because a user is waiting.

  The deadline is deliberately tighter than the interactive one (120s).
  `MovieSearch` and `TVShowSearch` walk their items one at a time and the Oban
  `:search` queue sets no execution timeout, so a per-indexer deadline is the
  only thing bounding a sweep: with `max_concurrency: 2`, one query costs up to
  `ceil(indexers / 2) * deadline`, multiplied again by every monitored item in
  the run. Nobody is waiting on the answer, so a slow host is worth much less
  patience here than in the manual dialog. 60s still clears the 30-45s a
  Prowlarr or Jackett instance can legitimately take when it fans out to a cold
  upstream tracker, while halving the worst-case tail.

  Override with `:background_deadline_ms` in the `:indexer_search` config block,
  alongside `:background_max_concurrency`.
  """
  @spec background_search_opts() :: keyword()
  def background_search_opts do
    config = Application.get_env(:mydia, :indexer_search, [])
    concurrency = config[:background_max_concurrency] || 2
    deadline_ms = config[:background_deadline_ms] || 60_000

    [max_concurrency: concurrency, deadline_ms: deadline_ms, skip_capped_trackers: true]
  end

  @doc """
  The `search_all/2` options that scope a search to the indexers chosen for
  the library holding `media_item` (its `library_path_id`).

  Returns `[]`, meaning every enabled indexer, when the item has no library,
  the library is a runtime (env/YAML) one, or it selects no indexers.
  """
  @spec library_search_opts(map() | nil) :: keyword()
  def library_search_opts(%{library_path_id: library_path_id}) do
    case Settings.library_indexer_selection(library_path_id) do
      selection when map_size(selection) > 0 -> [indexer_selection: selection]
      _ -> []
    end
  end

  def library_search_opts(_media_item), do: []

  # Keeps the configs a library selected. A Prowlarr config with listed
  # Prowlarr indexer ids searches only those, intersected with the config's own
  # scope when it has one; a config left with no indexers is skipped.
  defp apply_indexer_selection(configs, selection)
       when is_map(selection) and map_size(selection) > 0 do
    Enum.flat_map(configs, fn config ->
      case Map.fetch(selection, to_string(config.id)) do
        :error -> []
        {:ok, []} -> [config]
        {:ok, ids} -> narrow_to_indexer_ids(config, ids)
      end
    end)
  end

  defp apply_indexer_selection(configs, _selection), do: configs

  defp narrow_to_indexer_ids(%{type: :prowlarr} = config, ids) do
    scope = Enum.map(Map.get(config, :indexer_ids) || [], &to_string/1)

    case if(scope == [], do: ids, else: Enum.filter(ids, &(&1 in scope))) do
      [] -> []
      narrowed -> [%{config | indexer_ids: narrowed}]
    end
  end

  # Only Prowlarr fronts selectable sub-indexers; anything else listed with
  # ids is searched whole.
  defp narrow_to_indexer_ids(config, _ids), do: [config]

  @default_search_timeout_ms 100_000

  @doc """
  The HTTP receive timeout an indexer search uses when its config sets none.

  It sits just under the 120s interactive deadline so that deadline, not the
  HTTP client, decides when a manual search gives up. Aggregators like
  Prowlarr and Jackett can take 30-45s on a cold upstream tracker, which the
  old 30s default cut off on the first search after a long idle (#1051).
  Background sweeps are still bounded by `background_search_opts/0`'s 60s
  task deadline.
  """
  @spec default_search_timeout_ms() :: pos_integer()
  def default_search_timeout_ms, do: @default_search_timeout_ms

  @doc """
  Tests the connection to an indexer.

  ## Examples

      iex> config = %{type: :prowlarr, base_url: "http://localhost:9696", api_key: "..."}
      iex> Mydia.Indexers.test_connection(config)
      {:ok, %{name: "Prowlarr", version: "1.0.0"}}
  """
  @spec test_connection(Settings.IndexerConfig.t() | map()) ::
          {:ok, map()} | {:error, Adapter.Error.t()}
  def test_connection(%Settings.IndexerConfig{} = config) do
    adapter_config = indexer_config_to_adapter_config(config)
    test_connection(adapter_config)
  end

  def test_connection(%{type: type} = config) when is_atom(type) do
    adapter_config = maybe_convert_base_url(config)

    with {:ok, adapter} <- Adapter.Registry.get_adapter(type) do
      adapter.test_connection(adapter_config)
    end
  end

  @doc """
  Gets the capabilities of an indexer.

  ## Examples

      iex> config = %{type: :prowlarr, base_url: "http://localhost:9696", api_key: "..."}
      iex> Mydia.Indexers.get_capabilities(config)
      {:ok, %{searching: %{...}, categories: [...]}}
  """
  @spec get_capabilities(Settings.IndexerConfig.t() | map()) ::
          {:ok, map()} | {:error, Adapter.Error.t()}
  def get_capabilities(%Settings.IndexerConfig{} = config) do
    adapter_config = indexer_config_to_adapter_config(config)
    get_capabilities(adapter_config)
  end

  def get_capabilities(%{type: type} = config) when is_atom(type) do
    with {:ok, adapter} <- Adapter.Registry.get_adapter(type) do
      adapter.get_capabilities(config)
    end
  end

  @doc """
  The enabled indexers a library can be limited to, with the indexers behind
  each Prowlarr config (only those the config itself searches, and only
  enabled ones). Prowlarr instances are queried concurrently; one that cannot
  be reached is returned with an `error` and no indexer list.
  """
  @spec selectable_indexers() :: [SelectableIndexer.t()]
  def selectable_indexers do
    Settings.list_indexer_configs()
    |> Enum.filter(& &1.enabled)
    |> Task.async_stream(&selectable_indexer/1,
      timeout: 15_000,
      on_timeout: :kill_task,
      zip_input_on_exit: true
    )
    |> Enum.map(fn
      {:ok, selectable} ->
        selectable

      {:exit, {config, _reason}} ->
        %{selectable_base(config) | error: "Timed out listing Prowlarr indexers"}
    end)
  end

  defp selectable_indexer(%{type: :prowlarr} = config) do
    base = selectable_base(config)
    scope = Enum.map(config.indexer_ids || [], &to_string/1)

    case list_prowlarr_indexers(config) do
      {:ok, indexers} ->
        listed =
          indexers
          |> Enum.filter(& &1.enabled)
          |> Enum.filter(&(scope == [] or to_string(&1.id) in scope))
          |> Enum.map(&Map.take(&1, [:id, :name, :protocol]))

        %{base | prowlarr_indexers: listed}

      {:error, error} ->
        %{base | error: format_list_error(error)}
    end
  end

  defp selectable_indexer(config), do: selectable_base(config)

  defp selectable_base(config) do
    %SelectableIndexer{config_id: to_string(config.id), name: config.name, type: config.type}
  end

  defp format_list_error(%Adapter.Error{message: message}), do: message
  defp format_list_error(error), do: inspect(error)

  @doc """
  Lists all indexers available in a Prowlarr instance.

  This is used to populate the indexer selection UI when configuring
  which Prowlarr indexers to enable for searches.

  ## Parameters
    - `config` - Either an IndexerConfig struct or a map with connection details
                 (base_url, api_key required)

  ## Returns
    - `{:ok, indexers}` - List of %{id, name, enabled, protocol} maps
    - `{:error, reason}` - If the config is not Prowlarr or connection fails

  ## Examples

      iex> config = Settings.get_indexer_config!(id)
      iex> Mydia.Indexers.list_prowlarr_indexers(config)
      {:ok, [%{id: 1, name: "TorrentLeech", enabled: true, protocol: "torrent"}, ...]}
  """
  @spec list_prowlarr_indexers(Settings.IndexerConfig.t() | map()) ::
          {:ok, [map()]} | {:error, binary() | Adapter.Error.t()}
  def list_prowlarr_indexers(%Settings.IndexerConfig{type: :prowlarr} = config) do
    adapter_config = indexer_config_to_adapter_config(config)
    Adapter.Prowlarr.list_indexers(adapter_config)
  end

  def list_prowlarr_indexers(%Settings.IndexerConfig{type: type}) do
    {:error, "Cannot list indexers for type #{type} - only supported for Prowlarr"}
  end

  def list_prowlarr_indexers(%{base_url: base_url, api_key: api_key})
      when is_binary(base_url) and is_binary(api_key) do
    # Build a minimal adapter config from raw connection details
    fields = connection_fields(base_url)

    adapter_config = %{
      type: :prowlarr,
      host: fields.host,
      port: fields.port,
      api_key: api_key,
      use_ssl: fields.use_ssl,
      options: %{
        base_path: fields.base_path
      }
    }

    Adapter.Prowlarr.list_indexers(adapter_config)
  end

  def list_prowlarr_indexers(_config) do
    {:error, "Invalid config - requires base_url and api_key"}
  end

  @doc """
  Lists the Prowlarr indexers Prowlarr has paused after failures, within the
  scope this config searches. `{:ok, []}` for every non-Prowlarr config.
  """
  @spec prowlarr_paused_indexers(Settings.IndexerConfig.t() | map()) ::
          {:ok, [PausedIndexer.t()]} | {:error, String.t()}
  def prowlarr_paused_indexers(%Settings.IndexerConfig{type: :prowlarr} = config) do
    config
    |> indexer_config_to_adapter_config()
    |> Adapter.Prowlarr.list_paused_indexers()
    |> case do
      {:ok, paused} -> {:ok, paused}
      {:error, error} -> {:error, format_indexer_error(error)}
    end
  end

  def prowlarr_paused_indexers(_config), do: {:ok, []}

  @doc """
  `prowlarr_paused_indexers/1` for display: `[]` when Prowlarr can't be read.
  A missing hint is better than a failed page or search.
  """
  @spec paused_indexer_list(Settings.IndexerConfig.t() | map()) :: [PausedIndexer.t()]
  def paused_indexer_list(config) do
    case prowlarr_paused_indexers(config) do
      {:ok, paused} -> paused
      {:error, _} -> []
    end
  end

  @doc """
  Asks Prowlarr to test each paused indexer in this config's scope, one at a
  time, then re-reads what is still paused. User-triggered only: Mydia never
  retests on its own, the backoff is Prowlarr's.
  """
  @spec retest_paused_prowlarr_indexers(Settings.IndexerConfig.t() | String.t()) ::
          {:ok,
           %{
             outcomes: [{PausedIndexer.t(), :ok | {:error, String.t()}}],
             paused: [PausedIndexer.t()]
           }}
          | {:error, String.t()}
  def retest_paused_prowlarr_indexers(id) when is_binary(id) do
    with {:ok, config} <- fetch_indexer_config(id),
         do: retest_paused_prowlarr_indexers(config)
  end

  def retest_paused_prowlarr_indexers(%Settings.IndexerConfig{type: :prowlarr} = config) do
    adapter_config = indexer_config_to_adapter_config(config)

    with {:ok, paused} <- prowlarr_paused_indexers(config) do
      outcomes =
        Enum.map(paused, fn indexer ->
          case Adapter.Prowlarr.retest_indexer(adapter_config, indexer.id) do
            :ok -> {indexer, :ok}
            {:error, error} -> {indexer, {:error, format_indexer_error(error)}}
          end
        end)

      # Not paused_indexer_list/1: its [] on error would read as "nothing is
      # paused any more" and let the flash claim a recovery nobody confirmed.
      case prowlarr_paused_indexers(config) do
        {:ok, still_paused} ->
          {:ok, %{outcomes: outcomes, paused: still_paused}}

        {:error, reason} ->
          {:error, "tests ran, but re-reading Prowlarr's status failed: #{reason}"}
      end
    end
  end

  def retest_paused_prowlarr_indexers(%Settings.IndexerConfig{}),
    do: {:ok, %{outcomes: [], paused: []}}

  ## Private Functions

  # Only the lookup is rescued, so a failure during the retest itself is not
  # reported as a missing indexer. A database id raises Ecto.NoResultsError; a
  # "runtime::" id for an env indexer that no longer exists raises a plain
  # RuntimeError (Settings.ServiceConfigs.get_indexer_config!/2).
  defp fetch_indexer_config(id) do
    {:ok, Settings.get_indexer_config!(id)}
  rescue
    _ in [Ecto.NoResultsError, RuntimeError] -> {:error, "Indexer not found"}
  end

  # Defaults to searching every selected indexer at once, capped at 16. The
  # previous default of 2 meant six indexers at a normal 30s response took 90
  # seconds even when all were healthy, and a single wedged indexer held one of
  # only two slots for its whole duration. An explicit config value still wins,
  # so a deployment that deliberately throttled stays throttled.
  defp get_search_concurrency(indexer_count, opts) do
    Keyword.get(opts, :max_concurrency) ||
      Application.get_env(:mydia, :indexer_search, [])[:max_concurrency] ||
      min(max(indexer_count, 1), 16)
  end

  # 4x a normal 30s response: a backstop against a wedged connection, not a
  # latency budget.
  @doc false
  def search_deadline_ms(opts) do
    Keyword.get(opts, :deadline_ms) ||
      Application.get_env(:mydia, :indexer_search, [])[:deadline_ms] ||
      120_000
  end

  defp indexer_display_name(%{name: name}) when is_binary(name), do: name
  defp indexer_display_name(_config), do: "unknown"

  defp format_exit_reason(:timeout), do: "Timed out"
  defp format_exit_reason(reason), do: "Task crashed: #{inspect(reason)}"

  defp search_with_metrics(config, query, opts) do
    start_time = System.monotonic_time(:millisecond)
    SearchStats.Network.reset()

    {error, results, error_message} =
      case search(config, query, opts) do
        {:ok, results} ->
          # NZB min-post-age filter (#121), here rather than post-merge: a
          # relay (Prowlarr, Jackett) labels `SearchResult.indexer` with the
          # upstream name, which never matches this config's name.
          {nil, reject_too_fresh_nzbs_for_config(results, config), nil}

        {:error, error} ->
          unless SearchGate.deliberate_skip?(error) do
            Logger.warning("Indexer search failed for #{config.name}: #{inspect(error)}")
          end

          {error, [], format_indexer_error(error)}
      end

    duration = System.monotonic_time(:millisecond) - start_time
    http_requests = SearchStats.Network.take_requests()

    SearchStats.Telemetry.emit(config,
      kind: :search,
      outcome: if(error, do: SearchGate.outcome(error), else: :ok),
      duration_ms: duration,
      result_count: length(results),
      network_ms: SearchStats.Network.take_ms(),
      http_requests: http_requests,
      error_message: error_message
    )

    # After the search, not before: an indexer that failed during this very
    # search has just been paused, and the user should see that too.
    paused =
      if Keyword.get(opts, :report_paused, false), do: paused_indexer_list(config), else: []

    success = is_nil(error)

    metrics = %{
      paused: paused,
      indexer: config.name,
      indexer_id: Map.get(config, :id),
      success: success,
      duration_ms: duration,
      result_count: length(results),
      error: error_message,
      error_type: if(success, do: nil, else: error.type)
    }

    Logger.debug(
      "Indexer search: name=#{config.name}, success=#{success}, " <>
        "results=#{length(results)}, duration=#{duration}ms",
      http_requests: http_requests || 0
    )

    {metrics, results}
  end

  # Drops NZB results younger than `config.min_post_age_minutes`. No-op when
  # the config has no setting (nil/0) or the value isn't a positive integer,
  # so indexer configs that left the field blank pass through
  # unchanged. Torrent results and NZB results without a
  # parsed `usenet_date` are always kept — the filter is opt-in per indexer.
  defp reject_too_fresh_nzbs_for_config(results, config) do
    case Map.get(config, :min_post_age_minutes) do
      minutes when is_integer(minutes) and minutes > 0 ->
        now = DateTime.utc_now()
        cutoff_seconds = minutes * 60

        Enum.reject(results, fn r ->
          case {Map.get(r, :download_protocol), Map.get(r, :usenet_date)} do
            {:nzb, %DateTime{} = posted} ->
              if DateTime.diff(now, posted, :second) < cutoff_seconds do
                Logger.debug(
                  "Filtered too-fresh NZB",
                  indexer_config: config.name,
                  title: Map.get(r, :title),
                  usenet_date: posted
                )

                true
              else
                false
              end

            _ ->
              false
          end
        end)

      _ ->
        results
    end
  end

  defp format_indexer_error(%Adapter.Error{message: message}), do: message

  defp filter_by_seeders(results, min_seeders) when min_seeders > 0 do
    # NZB results have nil seeders; the min-seeders setting is torrent-only.
    Enum.filter(results, fn result -> is_nil(result.seeders) or result.seeders >= min_seeders end)
  end

  defp filter_by_seeders(results, _min_seeders), do: results

  defp rank_results(results, search_query, min_seeders) do
    # Use the unified ReleaseRanker for consistent scoring across manual and automated searches
    # This provides sophisticated ranking with size scoring, age scoring, seeder ratio multipliers,
    # and title relevance scoring
    ranked_results =
      ReleaseRanker.rank_all(results, min_seeders: min_seeders, search_query: search_query)

    # Extract the SearchResult from each RankedResult to maintain the expected return type
    Enum.map(ranked_results, fn ranked -> ranked.result end)
  end

  @doc false
  def indexer_config_to_adapter_config(%Settings.IndexerConfig{} = config) do
    # Resolve environment variable inheritance if env_name is set
    resolved_config = Settings.resolve_env_inheritance(config)

    fields = connection_fields(resolved_config.base_url)
    settings = resolved_config.connection_settings || %{}

    # Get timeout from connection_settings or use default
    timeout =
      case settings do
        %{"timeout" => timeout} when is_integer(timeout) -> timeout
        _ -> @default_search_timeout_ms
      end

    %{
      type: resolved_config.type,
      name: resolved_config.name,
      host: fields.host,
      port: fields.port,
      api_key: resolved_config.api_key,
      use_ssl: fields.use_ssl,
      options: %{
        indexer_ids: resolved_config.indexer_ids || [],
        categories: resolved_config.categories || [],
        rate_limit: resolved_config.rate_limit,
        timeout: timeout,
        base_path: fields.base_path,
        api_path: Map.get(settings, "api_path", "/api")
      }
    }
  end

  # Converts a plain config map with base_url into the adapter format with host/port/use_ssl.
  # This handles the case where test_connection is called from the UI with a raw config map
  # rather than an IndexerConfig struct.
  defp maybe_convert_base_url(%{base_url: base_url} = config) when is_binary(base_url) do
    fields = connection_fields(base_url)

    # Callers that pass options explicitly (the UI's Test Connection payload)
    # must keep every value they supplied; anything they omitted falls back to
    # the adapter defaults rather than being silently undefined.
    options =
      Map.merge(
        %{indexer_ids: [], categories: [], base_path: fields.base_path, api_path: "/api"},
        Map.get(config, :options, %{})
      )

    config
    |> Map.put(:host, fields.host)
    |> Map.put(:port, fields.port)
    |> Map.put(:use_ssl, fields.use_ssl)
    |> Map.put(:name, Map.get(config, :name, "Test"))
    |> Map.put(:options, options)
  end

  defp maybe_convert_base_url(config), do: config

  # Splits a base URL into the fields adapters build request URLs from. Every
  # source (form, env, YAML, stored rows) goes through the same normalizer, so
  # base_path is nil or a prefix like "/prowlarr" and never "/" (#765).
  defp connection_fields(base_url) do
    uri = base_url |> Settings.IndexerConfig.normalize_url() |> URI.parse()

    %{
      host: uri.host || "localhost",
      port: uri.port || default_port(uri.scheme),
      use_ssl: uri.scheme == "https",
      base_path: uri.path
    }
  end

  defp default_port("https"), do: 443
  defp default_port("http"), do: 80
  defp default_port(_), do: 80
end
