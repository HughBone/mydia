defmodule MydiaWeb.DiscoverLive.AnimeTest do
  @moduledoc """
  The Anime browse type: its lists are TV discover queries pinned to anime,
  and its tabs, search and Custom filters stay on anime.
  """

  # async: false: connected LiveView tests cannot use the Postgres
  # non-shared sandbox, and the relay URL is global config.
  use MydiaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mydia.AccountsFixtures
  import Mydia.MetadataCacheHelpers

  alias Mydia.Accounts
  alias Mydia.Metadata.Cache

  setup %{conn: conn} do
    Cache.clear()
    warm_genre_cache(:tv_show, [])
    warm_genre_cache(:movie, [])

    bypass = Bypass.open()
    previous = Application.get_env(:mydia, :metadata_relay_url)
    Application.put_env(:mydia, :metadata_relay_url, "http://localhost:#{bypass.port}")

    on_exit(fn ->
      Cache.clear()

      case previous do
        nil -> Application.delete_env(:mydia, :metadata_relay_url)
        value -> Application.put_env(:mydia, :metadata_relay_url, value)
      end
    end)

    test_pid = self()

    for path <-
          ~w(/tmdb/tv/discover /tmdb/movies/discover /tmdb/tv/trending /tmdb/tv/search /tvdb/search) do
      Bypass.stub(bypass, "GET", path, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        send(test_pid, {:relay, path, conn.query_params})

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.resp(200, Jason.encode!(%{"results" => [], "total_pages" => 1}))
      end)
    end

    user = user_fixture(%{role: "admin"})
    %{conn: log_in_user(conn, user), user: user}
  end

  defp tv_discover_params do
    assert_receive {:relay, "/tmdb/tv/discover", params}
    params
  end

  defp today, do: Date.to_iso8601(Date.utc_today())

  test "the Anime segment opens anime trending", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/discover?type=anime")

    assert has_element?(view, "#discover-type-anime")

    params = tv_discover_params()
    assert params["with_genres"] == "16"
    assert params["with_original_language"] == "ja"
    assert params["air_date.lte"] == today()
    assert params["first_air_date.gte"]
    assert params["sort_by"] == "popularity.desc"
    assert has_element?(view, "[phx-value-category=trending].tab-active")
  end

  test "airing today asks for episodes airing today", %{conn: conn} do
    {:ok, _view, _html} = live(conn, ~p"/discover?type=anime&category=airing_today")

    params = tv_discover_params()
    assert params["with_genres"] == "16"
    assert params["air_date.gte"] == today()
    assert params["air_date.lte"] == today()
  end

  test "top rated keeps its own sort and vote floor", %{conn: conn} do
    {:ok, _view, _html} = live(conn, ~p"/discover?type=anime&category=top_rated")

    params = tv_discover_params()
    assert params["sort_by"] == "vote_average.desc"
    assert params["vote_count.gte"] == "300"
  end

  test "Custom stays on anime alongside the chosen genre", %{conn: conn} do
    {:ok, _view, _html} =
      live(conn, ~p"/discover?type=anime&category=discover&genre=10759&sort=first_air_date.desc")

    params = tv_discover_params()
    assert params["with_genres"] |> String.split(",") |> Enum.sort() == ["10759", "16"]
    assert params["with_original_language"] == "ja"
    assert params["sort_by"] == "first_air_date.desc"
    refute Map.has_key?(params, "air_date.gte")
  end

  test "a tab click stays on anime", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/discover?type=anime")

    view
    |> element("[phx-click=switch_category][phx-value-category=on_the_air]")
    |> render_click()

    assert_patch(view, ~p"/discover?#{%{"type" => "anime", "category" => "on_the_air"}}")
  end

  test "search from anime stays on anime", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/discover?type=anime")

    view |> element("#discover-search-form") |> render_submit(%{"q" => "frieren"})

    assert_patch(view, ~p"/discover?#{%{"type" => "anime", "q" => "frieren"}}")
  end

  test "anime has no country tab, and a home link falls back to trending",
       %{conn: conn, user: user} do
    pref = Accounts.get_user_preference!(user)

    {:ok, _} =
      Accounts.update_preference(pref, %{"preferences" => %{"discover_home_country" => "CA"}})

    {:ok, view, _html} = live(conn, ~p"/discover?type=anime&category=home")

    refute has_element?(view, "#discover-home-tab")
    refute has_element?(view, "#discover-country-settings-button")
    assert has_element?(view, "[phx-value-category=trending].tab-active")
  end
end
