defmodule Mydia.Library.ReleaseParserBareEpisodeTest do
  use ExUnit.Case, async: true

  alias Mydia.Library.ReleaseParser

  defp parse(path), do: ReleaseParser.parse_with_path(path)

  test "a leading bare number in a season folder is the episode" do
    result = parse("/tv/Hunter x Hunter (2011)/Season 1/001 - Departure x And x Friends.mp4")
    assert result.type == :tv_show
    assert result.season == 1
    assert result.episodes == [1]
  end

  test "a dash-delimited bare number after the show name is the episode" do
    assert parse("/tv/Show/Season 1/Show - 12 [1080p].mkv").episodes == [12]
  end

  test "a filename that is only a number is the episode" do
    assert parse("/tv/Show/Season 1/07.mkv").episodes == [7]
  end

  test "an explicit SxxEyy marker still wins" do
    assert parse("/tv/Show/Season 1/Show S01E03.mkv").episodes == [3]
  end

  test "a leading year-like number is not taken as an episode" do
    assert parse("/tv/Show/Season 1/2010 - Odyssey.mkv").episodes == []
  end
end
