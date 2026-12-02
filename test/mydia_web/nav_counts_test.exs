defmodule MydiaWeb.NavCountsTest do
  use ExUnit.Case, async: false

  alias MydiaWeb.NavCounts

  @counts %{downloads_count: 3, import_candidate_group_count: 1, pending_requests_count: 0}

  # A private instance fed by direct sends, with the counts injected, so it
  # needs no repo and other tests' broadcasts do not reach it.
  setup do
    test_pid = self()

    counts = fn ->
      send(test_pid, :counted)
      @counts
    end

    pid =
      start_supervised!(
        {NavCounts, name: :nav_counts_test, enabled: true, debounce_ms: 20, counts: counts}
      )

    NavCounts.subscribe()
    %{relay: pid}
  end

  test "a burst of domain messages counts once and broadcasts the counts once", %{relay: relay} do
    for id <- 1..5, do: send(relay, {:download_updated, "d#{id}"})

    assert_receive {:nav_counts_changed, @counts}, 500
    assert_received :counted
    refute_receive {:nav_counts_changed, _}, 100
    refute_received :counted
  end

  test "events outside media and downloads are ignored", %{relay: relay} do
    send(relay, {:event_created, %{category: "playback"}})
    refute_receive {:nav_counts_changed, _}, 100

    send(relay, {:event_created, %{category: "media"}})
    assert_receive {:nav_counts_changed, @counts}, 500
  end

  test "is not started when disabled" do
    assert :ignore = NavCounts.init(enabled: false)
  end
end
