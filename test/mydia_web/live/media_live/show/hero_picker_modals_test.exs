defmodule MydiaWeb.MediaLive.Show.HeroPickerModalsTest do
  @moduledoc """
  The hero column's Quality Profile and Library rows both used to
  be anchored daisyUI dropdowns. They are now buttons that open page-level
  modals, because the hero column is `overflow-y-auto` (see
  `MydiaWeb.MediaLive.Show.Components.hero_section/1`), which clips an
  anchored `.dropdown-content` menu once it runs past the column's remaining
  headroom, exactly the failure mode issue #465 already fixed once for a
  different surface. Confirmed by measuring the real page over CDP, not
  assumed from the CSS alone.

  These tests exercise the round trip through the actual button element
  (rather than pushing the underlying event by name), so a typo in the
  `phx-click` wiring fails loudly.
  """

  # Connected LiveView tests must stay sync: the Postgres sandbox is only
  # shared with the mount process when the case is not async.
  use MydiaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mydia.AccountsFixtures
  import Mydia.MediaFixtures
  import Mydia.SettingsFixtures
  import MydiaWeb.AuthHelpers

  setup %{conn: conn} do
    admin = admin_user_fixture()
    %{conn: log_in_user(conn, admin), admin: admin}
  end

  describe "quality profile modal" do
    test "the row is a button that opens the modal, and picking a profile closes it", %{
      conn: conn
    } do
      profile = quality_profile_fixture(%{name: "Profile #{System.unique_integer([:positive])}"})
      item = media_item_fixture(%{type: "movie", title: "Picker Movie", year: 2024})

      {:ok, view, _html} = live(conn, ~p"/media/#{item.id}")

      refute has_element?(view, "#quality-profile-modal")

      view
      |> element("button[title='Click to change quality profile']")
      |> render_click()

      assert has_element?(view, "#quality-profile-modal")
      assert has_element?(view, "#quality-profile-modal", profile.name)

      view
      |> element(
        "#quality-profile-modal button[phx-click='update_quality_profile'][phx-value-profile-id='#{profile.id}']"
      )
      |> render_click()

      refute has_element?(view, "#quality-profile-modal")
      assert Mydia.Repo.get!(Mydia.Media.MediaItem, item.id).quality_profile_id == profile.id
    end

    test "Cancel closes the modal without changing anything", %{conn: conn} do
      item = media_item_fixture(%{type: "movie", title: "Cancel Movie", year: 2024})

      {:ok, view, _html} = live(conn, ~p"/media/#{item.id}")

      view
      |> element("button[title='Click to change quality profile']")
      |> render_click()

      assert has_element?(view, "#quality-profile-modal")

      view
      |> element("#quality-profile-modal button", "Cancel")
      |> render_click()

      refute has_element?(view, "#quality-profile-modal")
      assert Mydia.Repo.get!(Mydia.Media.MediaItem, item.id).quality_profile_id == nil
    end
  end

  describe "target library modal" do
    test "the row is a button that opens the modal, and picking a library closes it", %{
      conn: conn
    } do
      library_path_fixture(%{type: "movies", path: "/tmp/hero-target-a"})
      library = library_path_fixture(%{type: "movies", path: "/tmp/hero-target-b"})
      item = media_item_fixture(%{type: "movie", title: "Target Library Movie", year: 2024})

      {:ok, view, _html} = live(conn, ~p"/media/#{item.id}")

      refute has_element?(view, "#target-library-modal")

      view
      |> element("button[data-test='target-library']")
      |> render_click()

      assert has_element?(view, "#target-library-modal")
      assert has_element?(view, "#target-library-modal", library.name)

      view
      |> element(
        "#target-library-modal button[phx-click='update_target_library'][phx-value-library-path-id='#{library.id}']"
      )
      |> render_click()

      refute has_element?(view, "#target-library-modal")
      assert Mydia.Repo.get!(Mydia.Media.MediaItem, item.id).library_path_id == library.id
    end
  end
end
