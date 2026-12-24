defmodule MydiaWeb.MediaLive.Show.ManualSearchWarningTest do
  # Connected LiveView tests cannot be async under the PostgreSQL sandbox.
  use MydiaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mydia.Factory

  setup %{conn: conn} do
    {conn, user} = register_and_log_in_user(conn, %{role: "admin"})
    %{conn: conn, user: user}
  end

  test "a TV show's Manual button warns first, and Cancel closes it", %{conn: conn} do
    show = insert(:tv_show, %{title: "Lantern Vale"})
    {:ok, view, _html} = live(conn, ~p"/media/#{show.id}")

    refute has_element?(view, "#manual-search-warning-modal[open]")
    view |> element("#manual-search-button") |> render_click()
    assert has_element?(view, "#manual-search-warning-modal[open]")
    refute has_element?(view, "#manual-search-modal")

    view |> element("#manual-search-warning-modal-cancel") |> render_click()
    refute has_element?(view, "#manual-search-warning-modal[open]")
    refute has_element?(view, "#manual-search-modal")
  end

  test "Continue anyway opens the whole-show manual search", %{conn: conn} do
    show = insert(:tv_show, %{title: "Lantern Vale"})
    {:ok, view, _html} = live(conn, ~p"/media/#{show.id}")

    view |> element("#manual-search-button") |> render_click()
    view |> element("#confirm-manual-search-btn") |> render_click()

    refute has_element?(view, "#manual-search-warning-modal[open]")
    assert has_element?(view, "#manual-search-modal")
  end

  test "a movie's Manual button searches without the warning", %{conn: conn} do
    movie = insert(:media_item, %{type: "movie", title: "Glass Harbor", year: 2031})
    {:ok, view, _html} = live(conn, ~p"/media/#{movie.id}")

    view |> element("#manual-search-button") |> render_click()

    refute has_element?(view, "#manual-search-warning-modal[open]")
    assert has_element?(view, "#manual-search-modal")
  end
end
