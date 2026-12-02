defmodule Mydia.Downloads.ManualReleaseTest do
  use ExUnit.Case, async: true

  import Mydia.DownloadsFixtures, only: [torrent_file_fixture: 0]

  alias Mydia.Downloads.ManualRelease
  alias Mydia.Downloads.TorrentHash
  alias Mydia.Indexers.SearchResult

  @hash "0123456789abcdef0123456789abcdef01234567"

  describe "from_magnet/1" do
    test "names the release after dn and reads its size from xl" do
      magnet = "magnet:?xt=urn:btih:#{@hash}&dn=Some.Movie.2020.1080p.BluRay&xl=4096"

      assert {:ok, %SearchResult{} = result} = ManualRelease.from_magnet("  #{magnet}\n")
      assert result.title == "Some.Movie.2020.1080p.BluRay"
      assert result.size == 4096
      assert result.download_url == magnet
      assert result.indexer == ManualRelease.indexer()
      assert result.download_protocol == :torrent
      assert result.quality.resolution == "1080p"
    end

    test "falls back to the info hash without a dn" do
      assert {:ok, result} = ManualRelease.from_magnet("magnet:?xt=urn:btih:#{@hash}")
      assert result.title == @hash
      assert result.size == 0
    end

    test "rejects anything that is not a magnet with an info hash" do
      assert {:error, :invalid_magnet} = ManualRelease.from_magnet("https://example.test/x")
      assert {:error, :invalid_magnet} = ManualRelease.from_magnet("magnet:?dn=nothing")
      assert {:error, :invalid_magnet} = ManualRelease.from_magnet("")
    end
  end

  describe "from_torrent_file/2" do
    test "titles the release from the filename and keys it by info hash" do
      body = torrent_file_fixture()
      {:ok, hash} = TorrentHash.extract_from_file(body)

      assert {:ok, result, ^body} =
               ManualRelease.from_torrent_file(body, "Some.Show.S01.720p.WEB.torrent")

      assert result.title == "Some.Show.S01.720p.WEB"
      assert result.indexer == ManualRelease.indexer()
      assert "magnet:?xt=urn:btih:" <> _ = result.download_url

      assert Mydia.Downloads.Blacklists.info_hash_from_url(result.download_url) ==
               String.downcase(hash)
    end

    test "rejects a file that is not torrent metainfo" do
      assert {:error, :invalid_torrent} = ManualRelease.from_torrent_file("<html>", "x.torrent")

      assert {:error, :invalid_torrent} =
               ManualRelease.from_torrent_file("d3:fooi1ee", "x.torrent")
    end
  end
end
