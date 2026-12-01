defmodule Mydia.Downloads.ByteSizeOverflowTest do
  @moduledoc """
  Regression tests for issue #278.

  `downloads.last_known_bytes` was declared `:integer`, which PostgreSQL
  realises as int4 (max 2,147,483,647). It holds byte counts, so any media file over ~2.1 GB crashed the write with
  `DBConnection.EncodeError` from `Postgrex.DefaultTypes.encode_params/3`.

  The value below is taken verbatim from the production crash report.

  These tests pass trivially on SQLite, whose INTEGER storage class is already
  64-bit, so they are only meaningful on PostgreSQL. See
  `Mydia.Repo.ByteColumnTypesTest` for the guard that stops a new int4 byte
  column from being added in the first place.
  """
  use Mydia.DataCase

  import Mydia.DownloadsFixtures

  alias Mydia.Downloads

  # Observed in the crash report on issue #278: ~8.3 GB.
  @over_int4_bytes 8_324_361_099

  describe "byte-size columns above the int4 ceiling" do
    test "downloads.last_known_bytes round-trips a value over 2.1 GB" do
      download = download_fixture(%{last_known_bytes: @over_int4_bytes})

      assert Downloads.get_download!(download.id).last_known_bytes == @over_int4_bytes
    end
  end
end
