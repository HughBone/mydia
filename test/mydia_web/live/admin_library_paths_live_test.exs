defmodule MydiaWeb.AdminLibraryPathsLiveTest do
  use MydiaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  alias Mydia.Accounts

  setup do
    unique_id = System.unique_integer([:positive])

    {:ok, user} =
      Accounts.create_user(%{
        email: "admin_#{unique_id}@example.com",
        username: "admin_#{unique_id}",
        password_hash: "$2b$12$test",
        role: "admin"
      })

    {:ok, token, _claims} = Mydia.Auth.Guardian.encode_and_sign(user)

    %{user: user, token: token}
  end

  describe "Authentication" do
    test "redirects unauthenticated users", %{conn: conn} do
      {:error, {:redirect, %{to: path}}} = live(conn, ~p"/admin/library-paths")
      assert path =~ "/auth"
    end
  end

  describe "Library Paths" do
    setup %{conn: conn, token: token} do
      start_supervised!(Mydia.Indexers.Health)

      conn =
        conn
        |> init_test_session(%{})
        |> put_session(:guardian_default_token, token)
        |> put_req_header("authorization", "Bearer #{token}")

      {:ok, view, _html} = live(conn, ~p"/admin/library-paths")
      %{conn: conn, view: view}
    end

    test "displays empty state when no paths exist", %{conn: conn, token: token} do
      Mydia.Settings.list_library_paths()
      |> Enum.each(fn library_path ->
        unless is_binary(library_path.id) and String.starts_with?(library_path.id, "runtime::") do
          Mydia.Settings.delete_library_path(library_path)
        end
      end)

      conn =
        conn
        |> init_test_session(%{})
        |> put_session(:guardian_default_token, token)
        |> put_req_header("authorization", "Bearer #{token}")

      {:ok, _view, html} = live(conn, ~p"/admin/library-paths")
      assert html =~ "Library Paths"
    end

    test "creates a new library path", %{view: view} do
      test_dir =
        Path.join(System.tmp_dir!(), "test_library_#{:erlang.unique_integer([:positive])}")

      File.mkdir_p!(test_dir)

      on_exit(fn ->
        File.rm_rf(test_dir)
      end)

      view
      |> element(~s{button[phx-click="new_library_path"]})
      |> render_click()

      view
      |> form("#library-path-form",
        library_path: %{
          path: test_dir,
          type: "movies",
          monitored: "true"
        }
      )
      |> render_submit()

      Process.sleep(100)

      html = render(view)
      assert html =~ test_dir
      refute has_element?(view, ~s{div[class*="modal-open"]})
    end

    test "saves a display name and shows it on the card", %{view: view} do
      test_dir =
        Path.join(System.tmp_dir!(), "test_named_#{:erlang.unique_integer([:positive])}")

      File.mkdir_p!(test_dir)
      on_exit(fn -> File.rm_rf(test_dir) end)

      view
      |> element(~s{button[phx-click="new_library_path"]})
      |> render_click()

      view
      |> form("#library-path-form",
        library_path: %{path: test_dir, type: "movies", monitored: "true", name: "Kids Movies"}
      )
      |> render_submit()

      Process.sleep(100)

      library_path = Enum.find(Mydia.Settings.list_library_paths(), &(&1.path == test_dir))
      assert library_path.name == "Kids Movies"
      assert has_element?(view, "#library-path-#{library_path.id}-name", "Kids Movies")
    end

    test "shows TV metadata source select for series libraries and persists it", %{view: view} do
      test_dir =
        Path.join(System.tmp_dir!(), "test_series_#{:erlang.unique_integer([:positive])}")

      File.mkdir_p!(test_dir)
      on_exit(fn -> File.rm_rf(test_dir) end)

      view
      |> element(~s{button[phx-click="new_library_path"]})
      |> render_click()

      # Type defaults to nil; switching to series reveals the gated select.
      html =
        view
        |> form("#library-path-form", library_path: %{type: "series"})
        |> render_change()

      assert html =~ "TV Metadata Source"

      view
      |> form("#library-path-form",
        library_path: %{
          path: test_dir,
          type: "series",
          monitored: "true",
          tv_metadata_source: "tmdb"
        }
      )
      |> render_submit()

      Process.sleep(100)

      library_path = Enum.find(Mydia.Settings.list_library_paths(), &(&1.path == test_dir))
      assert library_path.tv_metadata_source == :tmdb
    end

    test "hides TV metadata source select for movie libraries", %{view: view} do
      view
      |> element(~s{button[phx-click="new_library_path"]})
      |> render_click()

      html =
        view
        |> form("#library-path-form", library_path: %{type: "movies"})
        |> render_change()

      refute html =~ "TV Metadata Source"
    end

    test "shows a metadata source badge on every library, aligned across types", %{
      conn: conn,
      token: token
    } do
      {:ok, tmdb_series} =
        Mydia.Settings.create_library_path(%{
          path: "/tmp/series_#{System.unique_integer([:positive])}",
          type: "series",
          tv_metadata_source: "tmdb"
        })

      {:ok, tvdb_series} =
        Mydia.Settings.create_library_path(%{
          path: "/tmp/series_#{System.unique_integer([:positive])}",
          type: "series",
          tv_metadata_source: "tvdb"
        })

      {:ok, movie} =
        Mydia.Settings.create_library_path(%{
          path: "/tmp/movies_#{System.unique_integer([:positive])}",
          type: "movies"
        })

      conn =
        conn
        |> init_test_session(%{})
        |> put_session(:guardian_default_token, token)
        |> put_req_header("authorization", "Bearer #{token}")

      {:ok, view, _html} = live(conn, ~p"/admin/library-paths")

      # Every library shows a source badge (scoped per row), so the badge column
      # stays aligned across types: movies always source from TMDB, series use
      # their configured provider.
      assert has_element?(
               view,
               ~s{#library-path-#{movie.id} [data-tip="Metadata source"]},
               "TMDB"
             )

      assert has_element?(
               view,
               ~s{#library-path-#{tmdb_series.id} [data-tip="Metadata source"]},
               "TMDB"
             )

      assert has_element?(
               view,
               ~s{#library-path-#{tvdb_series.id} [data-tip="Metadata source"]},
               "TVDB"
             )

      on_exit(fn ->
        Enum.each([tmdb_series, tvdb_series, movie], &Mydia.Settings.delete_library_path/1)
      end)
    end

    test "offers JSON, CSV and per-file CSV library export links", %{view: view} do
      assert has_element?(
               view,
               ~s|#library-export-json[href="/api/v1/library/export?format=json"]|
             )

      assert has_element?(view, ~s|#library-export-csv[href="/api/v1/library/export?format=csv"]|)

      assert has_element?(
               view,
               ~s|#library-export-files-csv[href="/api/v1/library/export?format=files_csv"]|
             )
    end
  end

  describe "Automatic scanning" do
    setup %{conn: conn, token: token} do
      start_supervised!(Mydia.Indexers.Health)

      conn =
        conn
        |> init_test_session(%{})
        |> put_session(:guardian_default_token, token)
        |> put_req_header("authorization", "Bearer #{token}")

      {:ok, view, _html} = live(conn, ~p"/admin/library-paths")
      %{conn: conn, view: view}
    end

    test "the form exposes an automatic scanning control", %{view: view} do
      open_new_form(view)

      assert has_element?(view, ~s{select[name="library_path[scan_interval]"]})
    end

    test "choosing an interval persists it", %{view: view} do
      dir = tmp_library_dir()

      open_new_form(view)

      view
      |> form("#library-path-form",
        library_path: %{
          path: dir,
          type: "movies",
          monitored: "true",
          scan_interval: "3600"
        }
      )
      |> render_submit()

      Process.sleep(100)

      assert saved_path(dir).scan_interval == 3600
    end

    test "the Off option saves a nil interval, meaning manual only", %{view: view} do
      dir = tmp_library_dir()

      open_new_form(view)

      view
      |> form("#library-path-form",
        library_path: %{
          path: dir,
          type: "movies",
          monitored: "true",
          scan_interval: ""
        }
      )
      |> render_submit()

      Process.sleep(100)

      assert saved_path(dir).scan_interval == nil
    end

    test "limits a library to selected Prowlarr indexers", %{view: view} do
      bypass = Bypass.open()

      Mydia.IndexerMock.mock_prowlarr_indexers(bypass,
        indexers: [
          %{"id" => 4, "name" => "Alpha", "enable" => true, "protocol" => "torrent"},
          %{"id" => 9, "name" => "Beta", "enable" => true, "protocol" => "usenet"}
        ]
      )

      config =
        Mydia.SettingsFixtures.indexer_config_fixture(%{
          name: "prowlarr-#{System.unique_integer([:positive])}",
          base_url: "http://localhost:#{bypass.port}"
        })

      dir = tmp_library_dir()
      open_new_form(view)
      render_async(view)

      view
      |> form("#library-path-form", library_path: %{indexer_scope: "selected"})
      |> render_change()

      assert has_element?(view, "#library-indexer-#{config.id}-4")
      assert has_element?(view, "#library-indexer-#{config.id}-9")

      view
      |> form("#library-path-form",
        library_path: %{
          path: dir,
          type: "movies",
          monitored: "true",
          indexer_scope: "selected",
          indexer_selection: %{config.id => ["9"]}
        }
      )
      |> render_submit()

      assert saved_path(dir).indexer_selection == %{config.id => ["9"]}
    end

    test "the editor is the shared modal with Monitored in the header", %{view: view} do
      open_new_form(view)

      assert has_element?(view, "#library-path-modal .modal-box.max-w-2xl .w-10.h-10.rounded-xl")

      assert has_element?(
               view,
               ~s(#library-path-modal input[type=checkbox][form="library-path-form"])
             )
    end
  end

  describe "runtime library paths" do
    @runtime_path "/media/env-films"
    @runtime_id "runtime::library_path::/media/env-films"

    setup %{conn: conn, token: token} do
      start_supervised!(Mydia.Indexers.Health)

      original = Application.get_env(:mydia, :runtime_config)

      on_exit(fn ->
        if original,
          do: Application.put_env(:mydia, :runtime_config, original),
          else: Application.delete_env(:mydia, :runtime_config)
      end)

      base = Mydia.Config.Schema.defaults()

      Application.put_env(:mydia, :runtime_config, %{
        base
        | library_paths: [%{path: @runtime_path, type: :movies}]
      })

      conn =
        conn
        |> init_test_session(%{})
        |> put_session(:guardian_default_token, token)
        |> put_req_header("authorization", "Bearer #{token}")

      {:ok, view, _html} = live(conn, ~p"/admin/library-paths")
      %{view: view}
    end

    test "a runtime library path can be viewed but not deleted", %{view: view} do
      row = "[id='library-path-#{@runtime_id}']"

      assert has_element?(view, "#{row} .badge-primary", "ENV")
      refute has_element?(view, "#{row} button[title='View settings'][disabled]")
      assert has_element?(view, "#{row} button[title=Delete][disabled]")
    end

    test "a runtime library path opens read-only and refuses changes", %{view: view} do
      render_click(view, "edit_library_path", %{"id" => @runtime_id})
      assert has_element?(view, "#library-path-modal")
      assert has_element?(view, "#library-path-fieldset[disabled]")
      refute has_element?(view, "#library-path-form button[type=submit]")

      render_submit(view, "save_library_path", %{"library_path" => %{"path" => "/elsewhere"}})
      assert has_element?(view, "#library-path-modal")
      refute has_element?(view, "[id='library-path-/elsewhere']")

      html = render_click(view, "delete_library_path", %{"id" => @runtime_id})
      assert html =~ "environment"
      assert has_element?(view, "[id='library-path-#{@runtime_id}']")
    end
  end

  defp open_new_form(view) do
    view |> element(~s{button[phx-click="new_library_path"]}) |> render_click()
  end

  defp tmp_library_dir do
    dir = Path.join(System.tmp_dir!(), "scan_interval_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp saved_path(dir) do
    Enum.find(Mydia.Settings.list_library_paths(), &(&1.path == dir))
  end
end
