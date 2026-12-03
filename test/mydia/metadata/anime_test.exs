defmodule Mydia.Metadata.AnimeTest do
  use ExUnit.Case, async: true

  alias Mydia.Metadata.Anime

  @today ~D[2026-12-03]

  test "every list has options" do
    for list <- Anime.lists(),
        do: assert(Keyword.has_key?(Anime.list_opts(list, @today), :sort_by))
  end

  test "airing today is a one-day episode window" do
    opts = Anime.list_opts(:airing_today, @today)
    assert opts[:air_date_gte] == "2026-12-03"
    assert opts[:air_date_lte] == "2026-12-03"
  end

  test "on the air spans the coming week, like TMDB's own list" do
    opts = Anime.list_opts(:on_the_air, @today)
    assert opts[:air_date_gte] == "2026-12-03"
    assert opts[:air_date_lte] == "2026-12-10"
  end

  test "trending is this week's episodes of shows that premiered in the last year" do
    opts = Anime.list_opts(:trending, @today)
    assert opts[:air_date_gte] == "2026-11-26"
    assert opts[:air_date_lte] == "2026-12-03"
    assert opts[:release_date_gte] == "2025-12-03"
  end

  test "upcoming starts tomorrow" do
    assert Anime.list_opts(:upcoming, @today)[:release_date_gte] == "2026-12-04"
  end

  test "ranked lists need a vote floor" do
    assert Anime.list_opts(:top_rated, @today)[:min_votes] > 0
    assert Anime.list_opts(:popular, @today)[:min_votes] > 0
  end
end
