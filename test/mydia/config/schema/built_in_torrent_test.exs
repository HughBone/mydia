defmodule Mydia.Config.Schema.BuiltInTorrentTest do
  use ExUnit.Case, async: true

  alias Mydia.Config.Schema.BuiltInTorrent

  test "ports must be in 1..65535" do
    for field <- [:listen_port, :api_port], value <- [0, 70_000] do
      cs = BuiltInTorrent.changeset(%BuiltInTorrent{}, %{field => value})
      refute cs.valid?
      assert Keyword.has_key?(cs.errors, field)
    end

    assert BuiltInTorrent.changeset(%BuiltInTorrent{}, %{listen_port: 65_535}).valid?
  end

  test "changeset/2 bounds the rate limits to what rqbit accepts" do
    # rqbit's limiter bursts at the limit and errors on a 16 KiB block larger than that.
    min = BuiltInTorrent.min_rate_limit_kib()
    max = BuiltInTorrent.max_rate_limit_kib()
    assert min == 16
    assert max == 4_194_303

    for ok <- [min, max] do
      assert BuiltInTorrent.changeset(%BuiltInTorrent{}, %{download_limit_kib: ok}).valid?
    end

    for bad <- [0, min - 1, max + 1] do
      refute BuiltInTorrent.changeset(%BuiltInTorrent{}, %{upload_limit_kib: bad}).valid?
    end
  end
end
