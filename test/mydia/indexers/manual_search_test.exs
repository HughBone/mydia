defmodule Mydia.Indexers.ManualSearchTest do
  # Mutates the adapter registry and application env.
  use Mydia.DataCase, async: false

  import Mydia.SettingsFixtures

  alias Mydia.Indexers
  alias Mydia.Indexers.Adapter.Registry
  alias Mydia.Indexers.ManualSearch

  defmodule StubAdapter do
    @moduledoc false
    # Reports `{query, config.name}` and the opts to the pid in
    # `:stub_indexer_pid`, and finds nothing.
    def search(config, query, opts) do
      if pid = Application.get_env(:mydia, :stub_indexer_pid) do
        send(pid, {:stub_indexer_search, query, config.name})
        send(pid, {:stub_indexer_opts, opts})
      end

      {:ok, []}
    end
  end

  setup do
    Registry.register(:newznab, StubAdapter)
    Application.put_env(:mydia, :stub_indexer_pid, self())

    on_exit(fn ->
      Application.delete_env(:mydia, :stub_indexer_pid)
      Indexers.register_adapters()
    end)

    first = indexer_config_fixture(%{type: :newznab, base_url: "http://localhost:5076"})
    {:ok, first: first}
  end

  test "a manual search tells the indexers it is interactive" do
    assert {:ok, [], []} = ManualSearch.run("Copper Lantern", 0, self(), "s1")
    assert_received {:stub_indexer_opts, opts}
    assert opts[:interactive] == true
  end

  test "reports its start and each indexer's progress to the caller" do
    assert {:ok, [], []} = ManualSearch.run("Copper Lantern", 0, self(), "s2")
    assert_received {:indexer_search_started, "s2", [_ | _]}
    assert_received {:indexer_progress, "s2", _progress}
  end

  test "an indexer id scopes the search to that indexer", %{first: first} do
    second = indexer_config_fixture(%{type: :newznab, base_url: "http://localhost:5077"})

    assert {:ok, [], []} = ManualSearch.run("Copper Lantern", 0, self(), "s3")
    assert collect_searched_names() == Enum.sort([first.name, second.name])

    assert {:ok, [], []} = ManualSearch.run("Copper Lantern", 0, self(), "s4", [first.id])

    assert collect_searched_names() == [first.name]
  end

  defp collect_searched_names(acc \\ []) do
    receive do
      {:stub_indexer_search, _query, name} -> collect_searched_names([name | acc])
      {:stub_indexer_opts, _opts} -> collect_searched_names(acc)
    after
      50 -> acc |> Enum.reverse() |> Enum.sort()
    end
  end
end
