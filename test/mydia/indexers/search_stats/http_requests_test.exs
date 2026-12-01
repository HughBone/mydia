defmodule Mydia.Indexers.SearchStats.HttpRequestsTest do
  @moduledoc """
  `http_requests` on the `[:mydia, :indexers, :search, :stop]` event: every
  request an indexer call sent to the tracker, counted against what Bypass saw.
  """
  # Attaches a global telemetry handler and registers adapters.
  use Mydia.DataCase, async: false

  import Mydia.SettingsFixtures

  alias Mydia.Indexers
  alias Mydia.Indexers.RateLimiter
  alias Mydia.Indexers.SearchStats.Telemetry

  setup do
    Indexers.register_adapters()
    ref = :telemetry_test.attach_event_handlers(self(), [Telemetry.event()])
    on_exit(fn -> :telemetry.detach(ref) end)

    {:ok, ref: ref, bypass: Bypass.open()}
  end

  defp event(ref) do
    assert_receive {[:mydia, :indexers, :search, :stop], ^ref, measurements, metadata}, 5_000
    {measurements, metadata}
  end

  # Every request Bypass answers is reported, whatever its path.
  defp count_hits(bypass, handler) do
    test_pid = self()

    Bypass.expect(bypass, fn conn ->
      send(test_pid, {:hit, conn.method, conn.request_path})
      handler.(conn)
    end)
  end

  defp hits do
    receive do
      {:hit, _method, _path} -> 1 + hits()
    after
      0 -> 0
    end
  end

  test "a Newznab search counts one request", %{ref: ref, bypass: bypass} do
    count_hits(bypass, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/xml")
      |> Plug.Conn.resp(200, """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0"><channel></channel></rss>
      """)
    end)

    config =
      indexer_config_fixture(%{
        name: "Imaginary Usenet",
        type: :newznab,
        base_url: "http://localhost:#{bypass.port}",
        api_key: "invented"
      })

    Indexers.search_all("Invented Lantern", indexer_ids: [config.id])

    {m, md} = event(ref)
    assert md.outcome == :ok
    assert m.http_requests == 1
    assert hits() == 1
  end

  defp empty_feed(conn) do
    conn
    |> Plug.Conn.put_resp_content_type("application/xml")
    |> Plug.Conn.resp(200, ~s(<?xml version="1.0"?><rss version="2.0"><channel></channel></rss>))
  end

  defp redirect_to(conn, location) do
    conn
    |> Plug.Conn.put_resp_header("location", location)
    |> Plug.Conn.resp(302, "")
  end

  for type <- [:newznab, :jackett] do
    test "a redirected #{type} search counts both requests", %{ref: ref, bypass: bypass} do
      count_hits(bypass, fn conn ->
        case conn.request_path do
          "/moved" <> _ -> empty_feed(conn)
          _ -> redirect_to(conn, "/moved")
        end
      end)

      config =
        indexer_config_fixture(%{
          name: "Imaginary Moved Feed",
          type: unquote(type),
          base_url: "http://localhost:#{bypass.port}",
          api_key: "invented"
        })

      Indexers.search_all("Invented Lantern", indexer_ids: [config.id])

      {m, _md} = event(ref)
      assert hits() == 2
      assert m.http_requests == 2
    end
  end

  test "a search skipped for a cooldown sends nothing and says so", %{ref: ref, bypass: bypass} do
    config =
      indexer_config_fixture(%{
        name: "Imaginary Cooling Relay",
        type: :jackett,
        base_url: "http://localhost:#{bypass.port}"
      })

    RateLimiter.record_rate_limited(config.id, nil)

    Indexers.search_all("Invented Lantern", indexer_ids: [config.id])

    {m, md} = event(ref)
    assert md.outcome == :skipped_cooldown
    assert Map.get(m, :http_requests) in [nil, 0]
  end
end
