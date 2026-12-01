defmodule Mydia.Downloads.TorrentFetch do
  @moduledoc """
  Turns a search result into input a download client accepts: refuses
  banned info hashes, then fetches the `.torrent` file or resolves the
  magnet link, following redirects. Holds no queue state.
  """

  alias Mydia.Downloads.ContentType
  alias Mydia.Downloads.Blacklists
  alias Mydia.Downloads.ReleaseBlacklist
  alias Mydia.Downloads.TorrentHash
  require Logger

  # Automatic grabs only: the search jobs pass `enforce_blacklist: true`, and a
  # release the operator picks by hand is an explicit override. An indexer that
  # links to a landing page reveals its torrent only once the link resolves, so
  # search time cannot match it by infohash. The ban it hits is copied onto the
  # result's own key, so the next search filters it before ranking and picks
  # another release.
  @doc false
  def refuse_banned_info_hash(torrent_input, search_result, opts) do
    with true <- Keyword.get(opts, :enforce_blacklist, false),
         hash when is_binary(hash) <- prepared_info_hash(torrent_input),
         %ReleaseBlacklist{} = ban <- Blacklists.active_by_info_hash(hash) do
      Logger.info("Blocked grab: infohash is blacklisted",
        indexer: search_result.indexer,
        title: search_result.title,
        info_hash: hash,
        banned_indexer: ban.indexer,
        failure_reason: ban.failure_reason
      )

      case Blacklists.alias_ban(ban, search_result, hash) do
        {:ok, _row} ->
          :ok

        {:error, reason} ->
          Logger.warning("Could not record the ban under this indexer",
            indexer: search_result.indexer,
            reason: inspect(reason)
          )
      end

      {:error, :blacklisted}
    else
      _not_banned -> :ok
    end
  end

  defp prepared_info_hash({:magnet, magnet}), do: Blacklists.info_hash_from_url(magnet)

  defp prepared_info_hash({:file, body, :torrent}) do
    case TorrentHash.extract({:file, body}, case: :lower) do
      {:ok, hash} -> hash
      {:error, _reason} -> nil
    end
  end

  defp prepared_info_hash(_torrent_input), do: nil

  @doc false
  def prepare_torrent_input(url, _indexer_name) do
    result =
      cond do
        # Magnet links can be used directly
        String.starts_with?(url, "magnet:") ->
          {:ok, {:magnet, url}}

        # For HTTP(S) URLs, download the torrent file content
        # This avoids redirect issues that download clients can't handle
        String.starts_with?(url, "http://") or String.starts_with?(url, "https://") ->
          download_torrent_file(url)

        # Unknown format, try as URL
        true ->
          {:ok, {:url, url}}
      end

    # Every torrent-producing path funnels back through here: the direct magnet
    # link above, a redirect to a magnet, a response body that *is* a magnet, a
    # magnet scraped out of an HTML page, and a `.torrent` file served by the
    # indexer. Enriching once at the exit keeps a trackerless release from
    # reaching the client with DHT as its only peer source, whether it arrived
    # as a magnet or as a file. NZB payloads carry no trackers and are left
    # alone. See `TorrentHash.ensure_trackers/1` and
    # `TorrentHash.ensure_torrent_trackers/1`.
    case result do
      {:ok, {:magnet, magnet}} ->
        {:ok, {:magnet, TorrentHash.ensure_trackers(magnet)}}

      {:ok, {:file, body, :torrent}} ->
        {:ok, {:file, TorrentHash.ensure_torrent_trackers(body), :torrent}}

      other ->
        other
    end
  end

  defp download_torrent_file(url) do
    Logger.info("Downloading file from #{log_origin(url)}")
    download_direct(url)
  end

  # A release URL from a private tracker carries the member's credential:
  # Gazelle puts `torrent_pass` and `authkey` in the query, UNIT3D puts the
  # rsskey in the path (`/torrent/download/<id>.<rsskey>`). `redact_url/1` can
  # only see the first, so log lines name the host and nothing after it.
  defp log_origin(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, port: port} when is_binary(scheme) and is_binary(host) ->
        URI.to_string(%URI{scheme: scheme, host: host, port: port})

      _ ->
        "(unparseable URL)"
    end
  end

  # Encodes a URL to ensure special characters in the path are properly escaped.
  # This handles URLs with spaces, brackets, and other characters that would
  # otherwise cause Req to fail with :invalid_request_target.
  # Example: "http://host/path/Movie Title (2008).nzb" becomes
  #          "http://host/path/Movie%20Title%20%282008%29.nzb"
  defp encode_url(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{path: nil} = uri ->
        # No path to encode
        URI.to_string(uri)

      %URI{path: path} = uri ->
        # Encode only the path portion, preserving the rest
        # Split path into segments and encode each one
        encoded_path =
          path
          |> String.split("/")
          |> Enum.map_join("/", fn segment ->
            # URI.encode/2 encodes special characters but preserves already-encoded ones
            URI.encode(segment, &URI.char_unreserved?/1)
          end)

        URI.to_string(%{uri | path: encoded_path})
    end
  end

  defp download_direct(url) do
    # Encode the URL to handle special characters (spaces, brackets, etc.)
    encoded_url = encode_url(url)

    # First check if the URL redirects to a magnet link
    # by manually following redirects (Req can't handle magnet: scheme)
    case follow_to_final_url(encoded_url) do
      {:ok, {:magnet, magnet_url}} ->
        Logger.debug("URL redirected to magnet link")
        {:ok, {:magnet, magnet_url}}

      {:ok, {:http, final_url}} ->
        case Req.get(final_url) do
          {:ok, %{status: 200, body: body}} when is_binary(body) ->
            # No body preview: a private torrent's announce URL holds the passkey.
            Logger.info("Successfully downloaded file (#{byte_size(body)} bytes)")
            classify_body(body)

          {:ok, %{status: status, body: body}} ->
            # Log the response body for debugging - it often contains error details
            body_preview =
              if is_binary(body) and byte_size(body) > 0 do
                String.slice(to_string(body), 0, 1000)
              else
                "(empty body)"
              end

            Logger.error(
              "Failed to download torrent file: HTTP #{status}, response: #{body_preview}"
            )

            {:error, {:download_failed, "HTTP #{status}: #{body_preview}"}}

          {:error, exception} ->
            Logger.error("Failed to download torrent file: #{inspect(exception)}")
            {:error, {:download_failed, "Connection error: #{inspect(exception)}"}}
        end

      {:error, :too_many_redirects} ->
        Logger.error("Too many redirects when downloading from: #{log_origin(url)}")
        {:error, {:download_failed, "Too many redirects (maximum 10)"}}

      {:error, {:redirect_error, message}} ->
        Logger.error("Redirect error for #{log_origin(url)}: #{message}")
        {:error, {:download_failed, "Redirect error: #{message}"}}

      {:error, {:http_error, exception}} ->
        Logger.error("HTTP error when downloading from #{log_origin(url)}: #{inspect(exception)}")
        {:error, {:download_failed, "Connection failed: #{inspect(exception)}"}}

      {:error, {:unexpected_status, status}} ->
        Logger.error("Unexpected HTTP status #{status} when downloading from: #{log_origin(url)}")
        {:error, {:download_failed, "Unexpected HTTP status: #{status}"}}
    end
  end

  defp follow_to_final_url(url, redirects_remaining \\ 10)

  defp follow_to_final_url(_url, 0),
    do: {:error, :too_many_redirects}

  defp follow_to_final_url(url, redirects_remaining) do
    # Try HEAD request first - use redirect: false to get redirect responses directly
    # instead of following them, which avoids exception handling
    case Req.head(url, redirect: false) do
      {:ok, %{status: status} = response} when status in 301..308 ->
        # This is a redirect response
        case get_location_header(response.headers) do
          nil ->
            Logger.error(
              "Redirect (#{status}) missing Location header for URL: #{log_origin(url)}"
            )

            {:error, {:redirect_error, "Redirect missing Location header"}}

          location ->
            if String.starts_with?(location, "magnet:") do
              {:ok, {:magnet, location}}
            else
              # Follow the redirect, encoding the location URL to handle special characters
              follow_to_final_url(encode_url(location), redirects_remaining - 1)
            end
        end

      {:ok, %{status: 200}} ->
        # No redirect, this is the final URL
        {:ok, {:http, url}}

      {:ok, %{status: 405}} ->
        # HEAD not allowed, try GET as fallback
        follow_to_final_url_with_get(url, redirects_remaining)

      {:ok, %{status: status, body: body}} ->
        body_preview =
          if is_binary(body) and byte_size(body) > 0 do
            String.slice(to_string(body), 0, 500)
          else
            "(empty body)"
          end

        Logger.error(
          "Unexpected HTTP status #{status} during redirect check for URL: #{log_origin(url)}, response: #{body_preview}"
        )

        {:error, {:unexpected_status, status}}

      {:error, exception} ->
        {:error, {:http_error, exception}}
    end
  end

  defp follow_to_final_url_with_get(url, redirects_remaining) do
    # Fallback to GET when HEAD is not allowed
    case Req.get(url, redirect: false) do
      {:ok, %{status: status} = response} when status in 301..308 ->
        # This is a redirect response
        case get_location_header(response.headers) do
          nil ->
            Logger.error(
              "Redirect (#{status}) missing Location header for URL: #{log_origin(url)}"
            )

            {:error, {:redirect_error, "Redirect missing Location header"}}

          location ->
            if String.starts_with?(location, "magnet:") do
              {:ok, {:magnet, location}}
            else
              # Follow the redirect, encoding the location URL to handle special characters
              follow_to_final_url(encode_url(location), redirects_remaining - 1)
            end
        end

      {:ok, %{status: 200}} ->
        # No redirect, this is the final URL
        {:ok, {:http, url}}

      {:ok, %{status: status, body: body}} ->
        body_preview =
          if is_binary(body) and byte_size(body) > 0 do
            String.slice(to_string(body), 0, 500)
          else
            "(empty body)"
          end

        Logger.error(
          "Unexpected HTTP status #{status} during GET redirect check for URL: #{log_origin(url)}, response: #{body_preview}"
        )

        {:error, {:unexpected_status, status}}

      {:error, exception} ->
        {:error, {:http_error, exception}}
    end
  end

  defp get_location_header(headers) do
    Enum.find_value(headers, fn
      {key, [value | _]} when key in ["location", "Location"] -> value
      {key, value} when key in ["location", "Location"] and is_binary(value) -> value
      _ -> nil
    end)
  end

  @doc false
  def maybe_add_opt(opts, _key, nil), do: opts
  def maybe_add_opt(opts, key, value), do: Keyword.put(opts, key, value)

  # Classifies a downloaded response body into a magnet link, a torrent/NZB
  # file, or an HTML page from which a magnet link can be scraped.
  #
  # Detection is structural (see ContentType) so trackerless torrents — whose
  # bencode dictionaries do not begin with `8:announce` — are recognised.
  defp classify_body(body) when is_binary(body) and byte_size(body) > 0 do
    case ContentType.detect(body) do
      :magnet ->
        {:ok, {:magnet, String.trim(body)}}

      type when type in [:torrent, :nzb] ->
        Logger.info("Detected #{type} file (#{byte_size(body)} bytes)")
        {:ok, {:file, body, type}}

      :unknown ->
        case extract_magnet_from_html(body) do
          {:ok, magnet_url} ->
            Logger.info("Extracted magnet link from HTML page")
            {:ok, {:magnet, magnet_url}}

          {:error, :no_magnet_found} ->
            Logger.error(
              "Downloaded body was not a recognised torrent/NZB/magnet, and no magnet link was found inside it"
            )

            {:error,
             {:download_failed, "Downloaded content was not a torrent, NZB, or magnet link"}}
        end
    end
  end

  defp classify_body(_),
    do: {:error, {:download_failed, "Empty response body"}}

  # Extracts a magnet link from HTML content
  # This is used when an indexer returns an HTML page (e.g., a torrent detail page)
  # instead of a torrent file
  defp extract_magnet_from_html(html) when is_binary(html) do
    # Parse HTML and look for magnet links
    case Floki.parse_document(html) do
      {:ok, document} ->
        # Try multiple strategies to find magnet links

        # Strategy 1: Look for anchor tags with href starting with "magnet:"
        magnet_links =
          document
          |> Floki.find("a[href^='magnet:']")
          |> Floki.attribute("href")

        # Strategy 2: Also check for data attributes or onclick handlers that might contain magnet
        magnet_from_data =
          if magnet_links == [] do
            document
            |> Floki.find("[data-href^='magnet:'], [data-url^='magnet:']")
            |> Floki.attribute("data-href")
            |> Kernel.++(
              document
              |> Floki.find("[data-href^='magnet:'], [data-url^='magnet:']")
              |> Floki.attribute("data-url")
            )
          else
            []
          end

        all_magnets = magnet_links ++ magnet_from_data

        # Strategy 3: Regex fallback - look for magnet links in raw HTML
        all_magnets =
          if all_magnets == [] do
            case Regex.scan(~r/magnet:\?xt=urn:[a-zA-Z0-9]+:[a-zA-Z0-9]+[^"'\s<>]*/, html) do
              [] -> []
              matches -> Enum.map(matches, fn [match] -> match end)
            end
          else
            all_magnets
          end

        case all_magnets do
          [magnet | _] ->
            # Clean up the magnet link (decode HTML entities)
            cleaned_magnet =
              magnet
              |> String.replace("&amp;", "&")
              |> String.trim()

            {:ok, cleaned_magnet}

          [] ->
            {:error, :no_magnet_found}
        end

      {:error, _reason} ->
        # Try regex fallback if Floki can't parse the HTML
        case Regex.run(~r/magnet:\?xt=urn:[a-zA-Z0-9]+:[a-zA-Z0-9]+[^"'\s<>]*/, html) do
          [magnet | _] ->
            cleaned_magnet =
              magnet
              |> String.replace("&amp;", "&")
              |> String.trim()

            {:ok, cleaned_magnet}

          nil ->
            {:error, :no_magnet_found}
        end
    end
  end
end
