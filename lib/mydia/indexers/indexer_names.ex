defmodule Mydia.Indexers.IndexerNames do
  @moduledoc """
  A library's indexers named in config (`LIBRARY_PATH_<N>_INDEXERS`).

  Each name is one of:

    * a Mydia indexer's name, which searches all of that indexer
    * the name of an indexer behind a Prowlarr connection (as Prowlarr lists
      it, or its numeric id)
    * the name of an indexer behind a Jackett connection (its title, or its
      Jackett id such as `1337x`)

  Names match case-insensitively. Prowlarr and Jackett connections not named
  themselves search only their indexers with a listed name, and nothing when
  none matches. Any other indexer is searched only when named.
  """

  @aggregators [:prowlarr, :jackett]

  @doc "Indexer types that front other indexers and so resolve names."
  def aggregators, do: @aggregators

  @doc "True when `names` is unset or names `config` itself, so all of it is searched."
  @spec whole?(map(), [String.t()] | nil) :: boolean()
  def whole?(_config, names) when names in [nil, []], do: true
  def whole?(config, names), do: listed?(names, [config.name])

  @doc "True when any of `candidates` (an indexer's name, id, ...) is in `names`."
  @spec listed?([String.t()], [String.t() | nil]) :: boolean()
  def listed?(names, candidates) do
    wanted = MapSet.new(names, &normalize/1)
    Enum.any?(candidates, &(is_binary(&1) and normalize(&1) in wanted))
  end

  defp normalize(name), do: name |> String.trim() |> String.downcase()
end
