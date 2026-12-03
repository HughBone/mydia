defmodule Mydia.Metadata.Anime do
  @moduledoc """
  Anime browse lists for Discover, built on TMDB's TV discover.

  TMDB has no anime endpoints, and its fixed TV lists (trending, popular, on
  the air, airing today) cannot be filtered. Each list is therefore a TV
  discover query pinned to anime (the Animation genre, Japanese original
  language, matching `Mydia.Media.RemoteFilter`'s anime hint), with the date
  window and sort that reproduce the fixed list:

    * on the air and airing today use `air_date`, which matches any episode
      airing in the window, exactly as TMDB's own TV lists do
    * trending is what is airing this week among shows that premiered in the
      last year. Plain popularity over currently airing anime is dominated by
      decades-old daily kids' shows, so the premiere bound is what makes this
      read as the current season
    * popular and top rated need a vote floor, or obscure titles with a
      handful of votes outrank the well-known ones

  Dates are passed in so a list is a pure function of the day it is built on.
  """

  @animation_genre_id "16"
  @original_language "ja"

  @lists [:trending, :popular, :top_rated, :on_the_air, :airing_today, :upcoming]

  @doc "The anime lists, in tab order."
  @spec lists() :: [atom()]
  def lists, do: @lists

  @doc """
  Discover options that keep any TV discover query to anime. Merge these into
  every anime query, including the Custom tab's.
  """
  @spec base_opts() :: keyword()
  def base_opts, do: [genres: @animation_genre_id, original_language: @original_language]

  @doc "The animation genre id that `base_opts/0` requires."
  @spec genre_id() :: String.t()
  def genre_id, do: @animation_genre_id

  @doc "The original language that `base_opts/0` requires."
  @spec original_language() :: String.t()
  def original_language, do: @original_language

  @doc """
  Discover options for one anime list on `today`, without the anime pins of
  `base_opts/0`.
  """
  @spec list_opts(atom(), Date.t()) :: keyword()
  def list_opts(:trending, today) do
    [
      sort_by: "popularity.desc",
      air_date_gte: iso(Date.add(today, -7)),
      air_date_lte: iso(today),
      release_date_gte: iso(Date.add(today, -365))
    ]
  end

  def list_opts(:popular, _today), do: [sort_by: "popularity.desc", min_votes: 100]

  def list_opts(:top_rated, _today), do: [sort_by: "vote_average.desc", min_votes: 300]

  def list_opts(:on_the_air, today) do
    [sort_by: "popularity.desc", air_date_gte: iso(today), air_date_lte: iso(Date.add(today, 7))]
  end

  def list_opts(:airing_today, today),
    do: [sort_by: "popularity.desc", air_date_gte: iso(today), air_date_lte: iso(today)]

  def list_opts(:upcoming, today),
    do: [sort_by: "popularity.desc", release_date_gte: iso(Date.add(today, 1))]

  defp iso(date), do: Date.to_iso8601(date)
end
