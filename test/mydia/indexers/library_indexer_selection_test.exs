defmodule Mydia.Indexers.LibraryIndexerSelectionTest do
  use Mydia.DataCase, async: false

  import Mydia.MediaFixtures
  import Mydia.SettingsFixtures

  alias Mydia.Indexers
  alias Mydia.Indexers.SearchScope
  alias Mydia.IndexerMock
  alias Mydia.Settings
  alias Mydia.Settings.LibraryPath

  describe "LibraryPath indexer selection" do
    test "normalizes the form's raw shape" do
      assert LibraryPath.normalize_indexer_selection(%{
               ~s(a) => ["*", "3"],
               "b" => ["7", "", "3", "7"],
               "c" => [""],
               "_" => [""]
             }) == %{"a" => [], "b" => ["3", "7"]}

      assert LibraryPath.normalize_indexer_selection(nil) == %{}
    end

    test "scope all clears the selection and scope selected requires one indexer" do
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

  describe "SearchScope.library_opts/1" do
    test "is empty without a library or a selection" do
      assert SearchScope.library_opts(%{library_path_id: nil}) == []
      assert SearchScope.library_opts(nil) == []

      library = library_path_fixture()
      assert SearchScope.library_opts(%{library_path_id: library.id}) == []
    end

    test "carries the library's selection" do
      library = library_path_fixture(%{indexer_selection: %{"a" => ["1"]}})

      assert SearchScope.library_opts(%{library_path_id: library.id}) ==
               [indexer_selection: %{"a" => ["1"]}]
    end

    test "a media item with no library uses the one its downloads import into" do
      library_path_fixture(%{
        type: "series",
        default_for_series: true,
        indexer_names: ["1337x", "EZTV"]
      })

      show = media_item_fixture(%{type: "tv_show", title: "Some Show"})
      assert is_nil(show.library_path_id)

      assert SearchScope.library_opts(show) == [indexer_names: ["1337x", "EZTV"]]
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
        IndexerMock.mock_prowlarr_indexers(bypass,
          indexers: [
            %{"id" => 3, "name" => "Films", "enable" => true},
            %{"id" => 7, "name" => "Nyaa.si", "enable" => true},
            %{"id" => 9, "name" => "Off", "enable" => false}
          ]
        )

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
        Indexers.search_all("Movie", SearchScope.library_opts(%{library_path_id: library.id}))

      assert_received {:searched, :chosen, query}
      assert query =~ "indexerIds=3"
      assert query =~ "indexerIds=7"
      refute_received {:searched, :other, _}
    end

    test "names search only the enabled Prowlarr indexers with those names" do
      {:ok, %{indexers_searched: 2}} =
        Indexers.search_all("Movie", indexer_names: ["films", "Off"])

      assert_received {:searched, :chosen, query}
      assert query =~ "indexerIds=3"
      refute query =~ "indexerIds=7"
      refute query =~ "indexerIds=9"
    end

    test "naming a Mydia indexer searches all of it", %{chosen: chosen} do
      {:ok, _} = Indexers.search_all("Movie", indexer_names: ["CHOSEN"], indexer_ids: [chosen.id])

      assert_received {:searched, :chosen, query}
      refute query =~ "indexerIds"
    end

    test "names no indexer has search nothing" do
      {:ok, %{results: []}} = Indexers.search_all("Movie", indexer_names: ["nope"])
      refute_received {:searched, _, _}
    end

    test "a library's names reach the search" do
      library = library_path_fixture(%{indexer_names: ["Nyaa.si"]})
      opts = SearchScope.library_opts(%{library_path_id: library.id})
      assert opts == [indexer_names: ["Nyaa.si"]]

      {:ok, _} = Indexers.search_all("Show", opts)
      assert_received {:searched, :chosen, query}
      assert query =~ "indexerIds=7"
      refute query =~ "indexerIds=3"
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
        Indexers.search_all("Movie",
          indexer_selection: %{chosen.id => ["3", "7"], other.id => ["7"]}
        )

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

  describe "SearchScope.selectable_indexers/0" do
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

      selectable = Enum.find(SearchScope.selectable_indexers(), &(&1.config_id == config.id))

      assert Enum.map(selectable.prowlarr_indexers, & &1.name) == ["Alpha", "Gamma"]
      assert selectable.error == nil
    end
  end

  describe "search_all/2 with names and Jackett" do
    setup do
      Indexers.register_adapters()

      Settings.list_indexer_configs()
      |> Enum.reject(&is_nil(&1.inserted_at))
      |> Enum.each(&Settings.update_indexer_config(&1, %{enabled: false}))

      test_pid = self()
      bypass = Bypass.open()

      Bypass.stub(bypass, "GET", "/api/v2.0/indexers/:id/results/torznab/api", fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        id = Enum.at(conn.path_info, 3)

        body =
          if conn.query_params["t"] == "indexers" do
            send(test_pid, {:listed, id})

            """
            <indexers>
              <indexer id="1337x" configured="true"><title>1337x</title></indexer>
              <indexer id="nyaasi" configured="true"><title>Nyaa.si</title></indexer>
              <indexer id="unused" configured="false"><title>Unused</title></indexer>
            </indexers>
            """
          else
            send(test_pid, {:jackett_searched, id})
            torznab_item("Movie.2020.1080p.#{id}")
          end

        conn |> Plug.Conn.put_resp_content_type("application/xml") |> Plug.Conn.resp(200, body)
      end)

      jackett =
        indexer_config_fixture(%{
          name: "Jackett",
          type: :jackett,
          base_url: "http://localhost:#{bypass.port}"
        })

      %{jackett: jackett}
    end

    test "searches the feed of each named indexer, by title or id" do
      {:ok, %{results: results}} =
        Indexers.search_all("Movie", indexer_names: ["nyaa.si", "1337X", "Unused"])

      assert_received {:jackett_searched, "nyaasi"}
      assert_received {:jackett_searched, "1337x"}
      refute_received {:jackett_searched, "all"}
      refute_received {:jackett_searched, "unused"}
      assert results |> Enum.map(& &1.indexer) |> Enum.sort() == ["1337x", "Nyaa.si"]
    end

    test "naming the Jackett connection searches all of it" do
      {:ok, _} = Indexers.search_all("Movie", indexer_names: ["jackett"])

      assert_received {:jackett_searched, "all"}
      refute_received {:listed, _}
    end

    test "no names searches all of Jackett" do
      {:ok, _} = Indexers.search_all("Movie", [])
      assert_received {:jackett_searched, "all"}
    end

    test "a manual search reports each Jackett indexer as its own row" do
      test_pid = self()

      {:ok, _} =
        Indexers.search_all("Movie",
          interactive: true,
          indexer_names: ["nyaa.si", "1337x"],
          on_start: &send(test_pid, {:started, &1}),
          on_indexer_result: &send(test_pid, {:settled, &1})
        )

      assert_received {:started, pending}
      assert pending |> Enum.map(& &1.indexer) |> Enum.sort() == ["1337x", "Nyaa.si"]
      assert Enum.all?(pending, &(&1.status == :pending))

      settled = for _ <- 1..2, do: assert_receive({:settled, progress}) && progress
      refute_received {:settled, _}

      assert settled |> Enum.map(&{&1.indexer, &1.status, &1.result_count}) |> Enum.sort() ==
               [{"1337x", :ok, 1}, {"Nyaa.si", :ok, 1}]

      assert MapSet.new(settled, & &1.indexer_id) == MapSet.new(pending, & &1.indexer_id)
      refute_received {:jackett_searched, "all"}
    end

    test "a manual search with no names lists every Jackett indexer" do
      test_pid = self()

      {:ok, %{results: results}} =
        Indexers.search_all("Movie",
          interactive: true,
          on_start: &send(test_pid, {:started, &1})
        )

      assert_received {:started, pending}
      assert pending |> Enum.map(& &1.indexer) |> Enum.sort() == ["1337x", "Nyaa.si"]
      assert length(results) == 2
      refute_received {:jackett_searched, "all"}
    end

    test "retrying one Jackett indexer's row searches only that feed" do
      test_pid = self()

      {:ok, _} =
        Indexers.search_all("Movie",
          interactive: true,
          on_start: &send(test_pid, {:started, &1})
        )

      assert_received {:started, pending}
      nyaa = Enum.find(pending, &(&1.indexer == "Nyaa.si"))
      flush_searches()

      {:ok, %{results: [result]}} =
        Indexers.search_all("Movie",
          interactive: true,
          indexer_ids: [nyaa.indexer_id],
          on_start: &send(test_pid, {:started, &1})
        )

      assert result.indexer == "Nyaa.si"
      assert_received {:started, [%{indexer_id: id}]}
      assert id == nyaa.indexer_id
      assert_received {:jackett_searched, "nyaasi"}
      refute_received {:jackett_searched, _}
    end

    defp flush_searches do
      receive do
        {:jackett_searched, _} -> flush_searches()
      after
        0 -> :ok
      end
    end

    test "names Jackett lacks search nothing there" do
      {:ok, %{results: []}} = Indexers.search_all("Movie", indexer_names: ["TorrentLeech"])
      refute_received {:jackett_searched, _}
    end

    defp torznab_item(title) do
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
        <channel>
          <item>
            <title>#{title}</title>
            <guid>https://tracker.test/t/#{title}</guid>
            <comments>https://tracker.test/t/#{title}</comments>
            <enclosure url="https://tracker.test/dl/#{title}.torrent" length="1000000000" />
            <torznab:attr name="seeders" value="10" />
            <torznab:attr name="peers" value="2" />
          </item>
        </channel>
      </rss>
      """
    end
  end
end
