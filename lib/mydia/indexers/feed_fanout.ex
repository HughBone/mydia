defmodule Mydia.Indexers.FeedFanout do
  @moduledoc """
  Splits a Jackett connection into the indexers behind it for a manual search.

  Jackett's "all" feed answers only once its slowest tracker has, and shows as
  one "Jackett" row. A manual search (`interactive: true`) instead lists the
  indexers the search covers up front (`Mydia.Indexers.Adapter.Jackett.feeds/2`,
  which applies the library's `:indexer_names`), shows one progress row per
  indexer, and reports each one's releases as it answers.

  The connection is still searched by one task through `SearchGate`, so it
  takes one rate-limit slot and one stats row per search, as before. Only the
  progress is per indexer: the adapter calls back per feed (`:on_feed_result`).

  A row's id is `"<config id>::feed::<jackett id>"`. Retrying that row passes
  the id as `:indexer_ids`, which searches that one feed again. Background
  searches are left whole: nobody watches their progress, and their low
  concurrency would make N feeds slower than one "all" request.

  When the listing fails, the connection is searched whole as before and its
  error surfaces on the usual single row.
  """

  alias Mydia.Indexers
  alias Mydia.Indexers.Adapter.Jackett
  alias Mydia.Indexers.Structs.IndexerProgress
  alias Mydia.Settings.IndexerConfig

  @separator "::feed::"
  @listing_timeout 15_000

  @enforce_keys [:config]
  defstruct [:config, :feeds]

  @type t :: %__MODULE__{config: map(), feeds: [map()] | nil}

  @doc "The config id a progress row id (plain or per feed) belongs to."
  @spec config_id(term()) :: term()
  def config_id(id) when is_binary(id), do: id |> String.split(@separator, parts: 2) |> hd()
  def config_id(id), do: id

  @doc """
  One unit per config: split into feeds for a manual search of a Jackett
  connection, whole otherwise.
  """
  @spec plan([map()], keyword()) :: [t()]
  def plan(configs, opts) do
    if Keyword.get(opts, :interactive, false) do
      restrictions = feed_restrictions(opts[:indexer_ids])

      configs
      |> Task.async_stream(&split(&1, opts[:indexer_names], restrictions),
        timeout: @listing_timeout,
        on_timeout: :kill_task,
        zip_input_on_exit: true
      )
      |> Enum.map(fn
        {:ok, unit} -> unit
        {:exit, {config, _reason}} -> %__MODULE__{config: config}
      end)
    else
      Enum.map(configs, &%__MODULE__{config: &1})
    end
  end

  @doc "The `:pending` rows `search_all/2` announces through `:on_start`."
  @spec pending([t()], pos_integer()) :: [IndexerProgress.t()]
  def pending(units, total) do
    Enum.flat_map(units, fn
      %__MODULE__{feeds: nil, config: config} ->
        [%IndexerProgress{indexer: display_name(config), indexer_id: config.id, total: total}]

      %__MODULE__{feeds: feeds, config: config} ->
        Enum.map(feeds, &%IndexerProgress{indexer: &1.title, indexer_id: row_id(config, &1)})
    end)
  end

  @doc """
  The search options for one unit's task. A split unit searches its feeds and
  reports each through `on_indexer_result`, telling `notify` (with `ref`)
  which rows it settled.
  """
  @spec search_opts(t(), keyword(), (IndexerProgress.t() -> term()), pid(), reference()) ::
          keyword()
  def search_opts(%__MODULE__{feeds: nil}, opts, _on_indexer_result, _notify, _ref), do: opts

  def search_opts(%__MODULE__{config: config, feeds: feeds}, opts, on_indexer_result, notify, ref) do
    on_feed_result = fn feed, result, duration_ms ->
      id = row_id(config, feed)
      send(notify, {ref, :feed_settled, config.id, id})
      on_indexer_result.(feed_progress(feed, id, result, duration_ms))
    end

    Keyword.merge(opts, jackett_feeds: feeds, on_feed_result: on_feed_result)
  end

  @doc """
  Settles the rows of a split unit its feeds never reported, after the unit's
  task ended with `status` and `error` (a failed gate, a crash or the
  deadline). Clears `ref`'s settle notices for these rows from the mailbox.
  """
  @spec settle_rest(t(), IndexerProgress.status(), String.t() | nil, reference(), fun()) :: :ok
  def settle_rest(
        %__MODULE__{config: config, feeds: feeds},
        status,
        error,
        ref,
        on_indexer_result
      ) do
    settled = drain(ref, config.id, MapSet.new())

    for feed <- feeds, id = row_id(config, feed), not MapSet.member?(settled, id) do
      on_indexer_result.(%IndexerProgress{
        indexer: feed.title,
        indexer_id: id,
        status: status,
        result_count: 0,
        error: error
      })
    end

    :ok
  end

  defp drain(ref, config_id, acc) do
    receive do
      {^ref, :feed_settled, ^config_id, id} -> drain(ref, config_id, MapSet.put(acc, id))
    after
      0 -> acc
    end
  end

  defp split(%{type: :jackett} = config, names, restrictions) do
    with {:ok, [_ | _] = feeds} <- config |> adapter_config() |> Jackett.feeds(names),
         [_ | _] = feeds <- restrict(feeds, Map.get(restrictions, to_string(config.id))) do
      %__MODULE__{config: config, feeds: feeds}
    else
      _ -> %__MODULE__{config: config}
    end
  end

  defp split(config, _names, _restrictions), do: %__MODULE__{config: config}

  defp adapter_config(%IndexerConfig{} = config),
    do: Indexers.indexer_config_to_adapter_config(config)

  defp adapter_config(config), do: config

  # `:indexer_ids` entries naming one feed ("<config>::feed::<id>"), by config.
  defp feed_restrictions(ids) when is_list(ids) do
    Enum.reduce(ids, %{}, fn id, acc ->
      case String.split(to_string(id), @separator, parts: 2) do
        [config_id, feed_id] -> Map.update(acc, config_id, [feed_id], &[feed_id | &1])
        _ -> acc
      end
    end)
  end

  defp feed_restrictions(_ids), do: %{}

  defp restrict(feeds, nil), do: feeds
  defp restrict(feeds, feed_ids), do: Enum.filter(feeds, &(&1.id in feed_ids))

  defp row_id(config, feed), do: "#{config.id}#{@separator}#{feed.id}"

  defp feed_progress(feed, id, {:ok, results}, duration_ms) do
    %IndexerProgress{
      indexer: feed.title,
      indexer_id: id,
      status: :ok,
      results: results,
      result_count: length(results),
      duration_ms: duration_ms
    }
  end

  defp feed_progress(feed, id, {:error, error}, duration_ms) do
    %IndexerProgress{
      indexer: feed.title,
      indexer_id: id,
      status: :error,
      result_count: 0,
      error: error_message(error),
      duration_ms: duration_ms
    }
  end

  defp error_message(%{message: message}) when is_binary(message), do: message
  defp error_message(error), do: inspect(error)

  defp display_name(%{name: name}) when is_binary(name), do: name
  defp display_name(_config), do: "unknown"
end
