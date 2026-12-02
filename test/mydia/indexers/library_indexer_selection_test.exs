defmodule Mydia.Indexers.LibraryIndexerSelectionTest do
  use Mydia.DataCase, async: false

  import Mydia.SettingsFixtures

  alias Mydia.Indexers
  alias Mydia.IndexerMock
  alias Mydia.Settings
  alias Mydia.Settings.LibraryPath

  describe "LibraryPath indexer selection" do
    test "normalizes the form's raw shape" do
      assert LibraryPath.normalize_indexer_selection(%{
               "a" => ["*", "3"],
               "b" => ["7", "", "3", "7"],
               "c" => [""],
               "_" => [""]
             }) == %{"a" => [], "b" => ["3", "7"]}

      assert LibraryPath.normalize_indexer_selection(nil) == %{}
    end

    test "\"all\" clears the selection and \"selected\" requires one indexer" do
      library = library_path_fixture(%{indexer_selection: %{"a" => ["1"]}})
      assert library.indexer_selection == %{"a" => ["1"]}

      changeset = LibraryPath.changeset(library, %{"indexer_scope" => "all"})
      assert Ecto.Changeset.get_field(changeset, :indexer_selection) == %{}

      changeset = LibraryPath.changeset(library, %{"indexer_scope" => "selected"})
      refute changeset.valid?
      assert changeset.errors[:indexer_selection]

      changeset =
        LibraryPath.changeset(library, %{
          "indexer_scope" => "selected",
          "indexer_selection" => %{"b" => ["*"]}
        })

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :indexer_selection) == %{"b" => []}
    end

    test "other updates keep the selection" do
      library = library_path_fixture(%{indexer_selection: %{"a" => ["1"]}})
      {:ok, updated} = Settings.update_library_path(library, %{"name" => "Renamed"})
      assert updated.indexer_selection == %{"a" => ["1"]}
    end
  end

  describe "library_search_opts/1" do
    test "is empty without a library or a selection" do
      assert Indexers.library_search_opts(%{library_path_id: nil}) == []
      assert Indexers.library_search_opts(nil) == []

      library = library_path_fixture()
      assert Indexers.library_search_opts(%{library_path_id: library.id}) == []
    end

    test "carries the library's selection" do
      library = library_path_fixture(%{indexer_selection: %{"a" => ["1"]}})

      assert Indexers.library_search_opts(%{library_path_id: library.id}) ==
               [indexer_selection: %{"a" => ["1"]}]
    end
  end

  describe "search_all/2 with a library selection" do
    setup do
      Indexers.register_adapters()

      Settings.list_indexer_configs()
      |> Enum.reject(&is_nil(&1.inserted_at))
      |> Enum.each(&Settings.update_indexer_config(&1, %{enabled: false}))

      test_pid = self()
      chosen = Bypass.open()
      other = Bypass.open()

      for {bypass, label} <- [{chosen, :chosen}, {other, :other}] do
        IndexerMock.mock_prowlarr_indexers(bypass)

        Bypass.stub(bypass, "GET", "/api/v1/search", fn conn ->
          send(test_pid, {:searched, label, Plug.Conn.fetch_query_params(conn).query_string})

          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.resp(200, "[]")
        end)
      end

      chosen_config =
        indexer_config_fixture(%{name: "chosen", base_url: "http://localhost:#{chosen.port}"})

      other_config =
        indexer_config_fixture(%{name: "other", base_url: "http://localhost:#{other.port}"})

      %{chosen: chosen_config, other: other_config}
    end

    test "searches only the selected Prowlarr indexers", %{chosen: chosen} do
      library = library_path_fixture(%{indexer_selection: %{chosen.id => ["3", "7"]}})

      {:ok, %{indexers_searched: 1}} =
        Indexers.search_all("Movie", Indexers.library_search_opts(%{library_path_id: library.id}))

      assert_received {:searched, :chosen, query}
      assert query =~ "indexerIds=3"
      assert query =~ "indexerIds=7"
      refute_received {:searched, :other, _}
    end

    test "a whole config searches Prowlarr unscoped", %{chosen: chosen} do
      {:ok, %{indexers_searched: 1}} =
        Indexers.search_all("Movie", indexer_selection: %{chosen.id => []})

      assert_received {:searched, :chosen, query}
      refute query =~ "indexerIds"
    end

    test "intersects with the config's own Prowlarr scope", %{chosen: chosen, other: other} do
      {:ok, chosen} = Settings.update_indexer_config(chosen, %{indexer_ids: ["3"]})
      {:ok, _other} = Settings.update_indexer_config(other, %{indexer_ids: ["9"]})

      {:ok, %{indexers_searched: 1}} =
        Indexers.search_all("Movie", indexer_selection: %{chosen.id => ["3", "7"], other.id => ["7"]})

      assert_received {:searched, :chosen, query}
      assert query =~ "indexerIds=3"
      refute query =~ "indexerIds=7"
      refute_received {:searched, :other, _}
    end

    test "no selection searches every enabled indexer" do
      {:ok, %{indexers_searched: searched}} = Indexers.search_all("Movie", [])
      assert searched >= 2
      assert_received {:searched, :chosen, _}
      assert_received {:searched, :other, _}
    end
  end

  describe "selectable_indexers/0" do
    test "lists the enabled Prowlarr indexers within the config's scope" do
      Settings.list_indexer_configs()
      |> Enum.reject(&is_nil(&1.inserted_at))
      |> Enum.each(&Settings.update_indexer_config(&1, %{enabled: false}))

      bypass = Bypass.open()

      IndexerMock.mock_prowlarr_indexers(bypass,
        indexers: [
          %{"id" => 1, "name" => "Alpha", "enable" => true, "protocol" => "torrent"},
          %{"id" => 2, "name" => "Beta", "enable" => false, "protocol" => "torrent"},
          %{"id" => 3, "name" => "Gamma", "enable" => true, "protocol" => "usenet"},
          %{"id" => 4, "name" => "Delta", "enable" => true, "protocol" => "torrent"}
        ]
      )

      config =
        indexer_config_fixture(%{
          name: "scoped",
          base_url: "http://localhost:#{bypass.port}",
          indexer_ids: ["1", "2", "3"]
        })

      selectable = Enum.find(Indexers.selectable_indexers(), &(&1.config_id == config.id))

      assert Enum.map(selectable.prowlarr_indexers, & &1.name) == ["Alpha", "Gamma"]
      assert selectable.error == nil
    end
  end
end
