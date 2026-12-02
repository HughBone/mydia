defmodule Mydia.Indexers.SearchScope do
  @moduledoc """
  Which indexer configs a `Mydia.Indexers.search_all/2` call covers.

  Every enabled config, narrowed by the `:indexer_ids` option (Mydia config
  ids) and by `:indexer_selection`, a library's choice of indexers
  (`Mydia.Settings.LibraryPath.indexer_selection`).

  A selection is `%{config_id => prowlarr_indexer_ids}`, set in the admin UI.
  A config it does not name is not searched. A Prowlarr
  config with listed ids searches only those, intersected with the config's own
  `indexer_ids` scope; one left with none is skipped. An empty list, or a
  non-Prowlarr config, searches the whole config. An empty selection searches
  every enabled config.

  `:indexer_names` (env `LIBRARY_PATH_<N>_INDEXERS`) keeps the configs it
  names, searched whole, and every Prowlarr and Jackett config, whose adapter
  then searches only the indexers behind it with a listed name
  (`Mydia.Indexers.IndexerNames`).
  """

  alias Mydia.Indexers
  alias Mydia.Indexers.Adapter
  alias Mydia.Indexers.FeedFanout
  alias Mydia.Indexers.IndexerNames
  alias Mydia.Indexers.Structs.SelectableIndexer
  alias Mydia.Library.TargetResolver
  alias Mydia.Media.MediaItem
  alias Mydia.Settings
  alias Mydia.Settings.LibraryPaths

  @doc "The enabled indexer configs a search with `opts` covers."
  @spec configs(keyword()) :: [map()]
  def configs(opts) do
    Settings.list_indexer_configs()
    |> Enum.filter(& &1.enabled)
    |> only_ids(Keyword.get(opts, :indexer_ids))
    |> apply_selection(Keyword.get(opts, :indexer_selection))
    |> only_named(Keyword.get(opts, :indexer_names))
  end

  @doc """
  The `search_all/2` options that keep a search to the indexers chosen for
  the library holding `media_item`. `[]`, meaning every enabled indexer, when
  it has no library or the library chose none.

  A media item without an explicit library resolves to the one its download
  would import into (`Mydia.Library.TargetResolver`: its files' library, the
  default for its kind, ...), so it searches that library's indexers rather
  than every indexer.
  """
  @spec library_opts(map() | nil) :: keyword()
  def library_opts(%MediaItem{library_path_id: nil} = media_item) do
    case TargetResolver.resolve(media_item) do
      {:ok, %{id: id}, _reason} -> scope_opts(id)
      {:error, _reason} -> []
    end
  end

  def library_opts(%{library_path_id: library_path_id}), do: scope_opts(library_path_id)

  def library_opts(_media_item), do: []

  defp scope_opts(library_path_id) do
    {selection, names} = LibraryPaths.library_indexer_scope(library_path_id)

    Enum.reject([indexer_selection: selection, indexer_names: names], fn {_key, value} ->
      value in [%{}, []]
    end)
  end

  @doc """
  The enabled indexers a library can be limited to, with the indexers behind
  each Prowlarr config (only enabled ones the config itself searches).
  Prowlarr instances are queried concurrently; one that cannot be reached is
  returned with an `error` and no indexer list.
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

  defp only_ids(configs, nil), do: configs

  # A per-feed row id (a retried Jackett indexer) keeps its connection.
  defp only_ids(configs, ids) do
    id_set = MapSet.new(ids, &FeedFanout.config_id/1)
    Enum.filter(configs, &MapSet.member?(id_set, &1.id))
  end

  defp apply_selection(configs, selection) when is_map(selection) and map_size(selection) > 0 do
    Enum.flat_map(configs, fn config ->
      case selected_ids(selection, config) do
        :error -> []
        {:ok, []} -> [config]
        {:ok, ids} -> narrow(config, ids)
      end
    end)
  end

  defp apply_selection(configs, _selection), do: configs

  defp selected_ids(selection, config), do: Map.fetch(selection, to_string(config.id))

  defp only_named(configs, [_ | _] = names) do
    Enum.filter(
      configs,
      &(&1.type in IndexerNames.aggregators() or IndexerNames.whole?(&1, names))
    )
  end

  defp only_named(configs, _names), do: configs

  defp narrow(%{type: :prowlarr} = config, ids) do
    ids = Enum.map(ids, &to_string/1)

    case config |> config_scope() |> intersect(ids) do
      [] -> []
      narrowed -> [%{config | indexer_ids: narrowed}]
    end
  end

  # Only Prowlarr fronts selectable indexers; anything else is searched whole.
  defp narrow(config, _ids), do: [config]

  defp config_scope(config), do: Enum.map(Map.get(config, :indexer_ids) || [], &to_string/1)

  defp intersect([], ids), do: ids
  defp intersect(scope, ids), do: Enum.filter(ids, &(&1 in scope))

  defp selectable_indexer(%{type: :prowlarr} = config) do
    base = selectable_base(config)
    scope = config_scope(config)

    case Indexers.list_prowlarr_indexers(config) do
      {:ok, indexers} ->
        listed =
          indexers
          |> Enum.filter(&(&1.enabled and (scope == [] or to_string(&1.id) in scope)))
          |> Enum.map(&Map.take(&1, [:id, :name, :protocol]))

        %{base | prowlarr_indexers: listed}

      {:error, %Adapter.Error{message: message}} ->
        %{base | error: message}

      {:error, error} ->
        %{base | error: inspect(error)}
    end
  end

  defp selectable_indexer(config), do: selectable_base(config)

  defp selectable_base(config) do
    %SelectableIndexer{config_id: to_string(config.id), name: config.name, type: config.type}
  end
end
