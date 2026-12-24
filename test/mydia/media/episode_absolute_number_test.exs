defmodule Mydia.Media.EpisodeAbsoluteNumberTest do
  use Mydia.DataCase, async: true

  import Mydia.MediaFixtures

  alias Mydia.Accounts.Scope
  alias Mydia.Media

  defp show_with_seasons(counts, absolute? \\ false) do
    show = media_item_fixture(%{type: "tv_show", title: "Show"})

    counts
    |> Enum.with_index(1)
    |> Enum.reduce(0, fn {count, season}, offset ->
      for ep <- 1..count do
        episode_fixture(%{
          media_item_id: show.id,
          season_number: season,
          episode_number: ep,
          absolute_number: if(absolute?, do: offset + ep)
        })
      end

      offset + count
    end)

    show
  end

  defp lookup(show, season, number) do
    case Media.get_episode_by_absolute_number(Scope.system(), show.id, season, number) do
      nil -> nil
      ep -> {ep.season_number, ep.episode_number}
    end
  end

  test "uses the provider's absolute number" do
    show = show_with_seasons([26, 32], true)
    assert lookup(show, 2, 27) == {2, 1}
    assert lookup(show, 1, 5) == {1, 5}
  end

  test "counts on from earlier seasons when there are no absolute numbers" do
    show = show_with_seasons([26, 32])
    assert lookup(show, 2, 27) == {2, 1}
    assert lookup(show, 2, 58) == {2, 32}
  end

  test "returns nil when the number lands outside the season" do
    show = show_with_seasons([26, 32])
    assert lookup(show, 2, 5) == nil
    assert lookup(show, 1, 30) == nil
  end
end
