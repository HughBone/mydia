defmodule MydiaWeb.MediaLive.Show.SubtitleBadgesTest do
  use MydiaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias MydiaWeb.MediaLive.Show.SubtitleComponents

  defp track(language, opts \\ []) do
    %{
      track_id: Keyword.get(opts, :track_id, 1),
      language: language,
      title: language,
      format: "srt",
      embedded: Keyword.get(opts, :embedded, false),
      origin: Keyword.get(opts, :origin, :provider),
      deliverable: true,
      offset_ms: 0
    }
  end

  defp badges(tracks) do
    render_component(&SubtitleComponents.subtitle_badges/1, tracks: tracks, id: "mf-1")
  end

  test "renders nothing when the file has no tracks" do
    assert badges([]) =~ ~r/\A\s*\z/
  end

  test "renders one badge per language" do
    html = badges([track("en"), track("es", track_id: 2)])

    assert html =~ "EN"
    assert html =~ "ES"
  end

  test "deduplicates a language carried by two tracks" do
    html = badges([track("en", origin: :embedded), track("en", track_id: 2, origin: :provider)])

    document = LazyHTML.from_fragment(html)
    codes = LazyHTML.query(document, "[data-subtitle-code]") |> Enum.to_list()

    assert length(codes) == 1
  end

  test "caps at three codes and collapses the rest into a plus-N badge" do
    tracks =
      ["en", "es", "fr", "de", "pt"]
      |> Enum.with_index()
      |> Enum.map(fn {lang, i} -> track(lang, track_id: i) end)

    html = badges(tracks)
    document = LazyHTML.from_fragment(html)

    assert LazyHTML.query(document, "[data-subtitle-code]") |> Enum.count() == 3
    assert html =~ "+2"
  end

  test "renders three codes with no overflow badge" do
    tracks =
      ["en", "es", "fr"]
      |> Enum.with_index()
      |> Enum.map(fn {lang, i} -> track(lang, track_id: i) end)

    html = badges(tracks)

    assert LazyHTML.from_fragment(html)
           |> LazyHTML.query("[data-subtitle-code]")
           |> Enum.count() == 3

    refute html =~ "+0"
    refute html =~ "+1"
  end
end
