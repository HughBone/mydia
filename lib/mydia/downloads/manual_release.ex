defmodule Mydia.Downloads.ManualRelease do
  @moduledoc """
  Builds a grabbable `SearchResult` from a release the operator supplies by
  hand in the manual search dialog: a pasted magnet link or an uploaded
  `.torrent` file.

  Both go through the ordinary grab pipeline (`Mydia.Downloads.grab_async/2`),
  so duplicate checks, client selection, file selection and tracker enrichment
  behave exactly as for an indexer result.

  A magnet becomes the result's `download_url` as is. A `.torrent` file's bytes
  cannot ride in a URL, so `from_torrent_file/2` returns them alongside the
  result, and the caller passes them to the grab as the `:torrent_file` option
  (see `Mydia.Downloads.Queue.ClientSelection.select_and_add_to_client/2`).
  The result's `download_url` is then a magnet built from the file's info hash,
  so the download row still carries the hash that blacklists, duplicate checks
  and re-grabs key on.
  """

  alias Mydia.Downloads.TorrentHash
  alias Mydia.Indexers.QualityParser
  alias Mydia.Indexers.SearchResult

  @indexer "Manual"

  # Generous: a torrent for a large season pack with small pieces is a few
  # MB. Shared with the upload's max_file_size so the limits never disagree.
  @max_torrent_bytes 10 * 1024 * 1024

  @doc "The indexer name recorded on a manually supplied release."
  @spec indexer() :: String.t()
  def indexer, do: @indexer

  @doc "The largest `.torrent` file accepted, in bytes."
  @spec max_torrent_bytes() :: pos_integer()
  def max_torrent_bytes, do: @max_torrent_bytes

  @doc """
  Builds a result from a pasted magnet link.

  The title comes from the magnet's `dn` parameter (falling back to the info
  hash) and the size from `xl` when present.
  """
  @spec from_magnet(String.t()) ::
          {:ok, SearchResult.t()} | {:error, :invalid_magnet}
  def from_magnet(magnet) when is_binary(magnet) do
    magnet = String.trim(magnet)

    with "magnet:?" <> query <- magnet,
         {:ok, hash} <- TorrentHash.extract_from_magnet(magnet) do
      params = decode_query(query)
      title = blank_to_nil(params["dn"]) || String.downcase(hash)
      {:ok, build(title, magnet, parse_size(params["xl"]))}
    else
      _ -> {:error, :invalid_magnet}
    end
  end

  def from_magnet(_magnet), do: {:error, :invalid_magnet}

  @doc """
  Builds a result from an uploaded `.torrent` file.

  `filename` is the name the browser sent; without its extension it becomes the
  release title, which is what the quality parser reads.

  Returns `{:ok, result, body}`; pass `body` to the grab as `:torrent_file`.
  """
  @spec from_torrent_file(binary(), String.t() | nil) ::
          {:ok, SearchResult.t(), binary()} | {:error, :invalid_torrent | :too_large}
  def from_torrent_file(body, filename) when is_binary(body) do
    with :ok <- check_size(body),
         true <- TorrentHash.valid_metainfo?(body),
         {:ok, hash} <- TorrentHash.extract_from_file(body) do
      title = title_from_filename(filename) || String.downcase(hash)

      # build_magnet/2 only returns nil for a malformed hash, which
      # extract_from_file/1 never produces.
      magnet = TorrentHash.build_magnet(hash, title)
      {:ok, build(title, magnet, 0), body}
    else
      {:error, :too_large} -> {:error, :too_large}
      _ -> {:error, :invalid_torrent}
    end
  end

  defp check_size(body) when byte_size(body) > @max_torrent_bytes, do: {:error, :too_large}
  defp check_size(_body), do: :ok

  defp build(title, download_url, size) do
    SearchResult.new(
      title: title,
      size: size,
      seeders: nil,
      leechers: nil,
      download_url: download_url,
      indexer: @indexer,
      download_protocol: :torrent,
      quality: QualityParser.parse(title)
    )
  end

  # URI.decode_query/1 raises on a malformed percent escape; a magnet with one
  # is still grabbable, it just has no readable name.
  defp decode_query(query) do
    URI.decode_query(query)
  rescue
    _ -> %{}
  end

  defp parse_size(nil), do: 0

  defp parse_size(value) do
    case Integer.parse(value) do
      {size, ""} when size >= 0 -> size
      _ -> 0
    end
  end

  defp title_from_filename(nil), do: nil

  defp title_from_filename(filename) do
    filename
    |> Path.basename()
    |> Path.rootname(".torrent")
    |> blank_to_nil()
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
