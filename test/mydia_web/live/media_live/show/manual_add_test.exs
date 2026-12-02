defmodule MydiaWeb.MediaLive.Show.ManualAddTest do
  use MydiaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mydia.AccountsFixtures
  import Mydia.MediaFixtures
  import MydiaWeb.AuthHelpers
  import Mydia.DownloadsFixtures, only: [torrent_file_fixture: 0]

  alias Mydia.Downloads.Download
  alias Mydia.Repo

  @hash "0123456789abcdef0123456789abcdef01234567"

  setup %{conn: conn} do
    conn = log_in_user(conn, admin_user_fixture())
    movie = media_item_fixture(%{type: "movie", title: "Some Movie", year: 2020})
    Phoenix.PubSub.subscribe(Mydia.PubSub, "downloads")
    %{conn: conn, movie: movie}
  end

  defp open_panel(conn, movie) do
    {:ok, view, _html} = live(conn, ~p"/media/#{movie.id}")
    render_click(view, "manual_search", %{})
    refute has_element?(view, "#manual-add-panel")
    view |> element("#manual-add-toggle") |> render_click()
    assert has_element?(view, "#manual-add-panel")
    view
  end

  test "a pasted magnet is grabbed for the media item", %{conn: conn, movie: movie} do
    view = open_panel(conn, movie)
    magnet = "magnet:?xt=urn:btih:#{@hash}&dn=Some.Movie.2020.2160p"

    view |> form("#manual-magnet-form", %{"magnet" => magnet}) |> render_submit()

    download = Repo.get_by(Download, title: "Some.Movie.2020.2160p")
    assert download.media_item_id == movie.id
    assert download.download_url == magnet
    assert download.indexer == "Manual"
    assert has_element?(view, "#manual-add-status")

    # No download client is configured, so the grab fails and the panel says so.
    id = download.id
    assert_receive {:grab_failed, %{download_id: ^id}}, 2_000
    render(view)
    assert has_element?(view, "#manual-add-status.alert-error")
  end

  test "an invalid magnet shows an error and grabs nothing", %{conn: conn, movie: movie} do
    view = open_panel(conn, movie)
    count = Repo.aggregate(Download, :count)

    view |> form("#manual-magnet-form", %{"magnet" => "not a magnet"}) |> render_submit()

    assert has_element?(view, "#manual-add-error")
    assert Repo.aggregate(Download, :count) == count
  end

  test "an uploaded .torrent file is grabbed", %{conn: conn, movie: movie} do
    view = open_panel(conn, movie)
    view |> element("#manual-add-tab-file") |> render_click()
    assert has_element?(view, "#manual-torrent-dropzone")

    file =
      file_input(view, "#manual-torrent-form", :torrent_file, [
        %{
          name: "Some.Movie.2020.1080p.torrent",
          content: torrent_file_fixture(),
          type: "application/x-bittorrent"
        }
      ])

    render_upload(file, "Some.Movie.2020.1080p.torrent")
    assert has_element?(view, "#manual-torrent-selected")

    view |> form("#manual-torrent-form") |> render_submit()

    download = Repo.get_by(Download, title: "Some.Movie.2020.1080p")
    assert download.media_item_id == movie.id
    assert "magnet:?xt=urn:btih:" <> _ = download.download_url
    assert has_element?(view, "#manual-add-status")
  end

  test "an upload that is not a torrent is refused", %{conn: conn, movie: movie} do
    view = open_panel(conn, movie)
    view |> element("#manual-add-tab-file") |> render_click()

    file =
      file_input(view, "#manual-torrent-form", :torrent_file, [
        %{name: "notes.torrent", content: "hello", type: "application/x-bittorrent"}
      ])

    render_upload(file, "notes.torrent")
    view |> form("#manual-torrent-form") |> render_submit()

    assert has_element?(view, "#manual-add-error")
    refute Repo.get_by(Download, title: "notes")
  end
end
