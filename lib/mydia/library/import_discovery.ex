defmodule Mydia.Library.ImportDiscovery do
  @moduledoc "Records scanned files as path-keyed candidates while preserving review decisions."
  require Logger
  alias Mydia.{ImportCandidates, Library}
  alias Mydia.Library.{MediaFile, PathAnchor, ReleaseParser}

  # Returns whether this path was newly discovered (had no candidate before),
  # which is what `insert_batch/3` counts toward `files_discovered`. A path
  # already owned by a live or trashed `media_file` is skipped entirely: no
  # candidate is written for it, matching the invariant that a `media_file`
  # can never be parentless (Task 1's `media_files` CHECK) and never was
  # meant to be revisited by a user-started import once something else
  # already owns it.
  def upsert(file_info, library_path) do
    relative_path = Path.relative_to(file_info.path, library_path.path)

    if owned_path?(library_path.id, relative_path) do
      false
    else
      parsed = ReleaseParser.parse_with_path(file_info.path)

      if MediaFile.parsed_type_compatible?(library_path.type, parsed.type) do
        existing = ImportCandidates.get_by_path(library_path.id, relative_path)
        attrs = candidate_scan_attrs(file_info, library_path, relative_path, existing, parsed)

        persist(attrs, existing)
      else
        Logger.debug("Skipping a library-type-incompatible file during import discovery",
          library_path_id: library_path.id,
          library_type: library_path.type,
          parsed_type: parsed.type,
          relative_path: relative_path
        )

        false
      end
    end
  end

  defp persist(attrs, existing) do
    case ImportCandidates.upsert(attrs) do
      {:ok, _candidate} ->
        is_nil(existing)

      {:error, changeset} ->
        Logger.warning("Could not upsert an import candidate during a scan",
          library_path_id: attrs.library_path_id,
          relative_path: attrs.relative_path,
          errors: inspect(changeset.errors)
        )

        false
    end
  end

  # Deliberately `list_media_files_by_relative_path/3` rather than
  # `get_media_file_by_relative_path/3`: the latter raises
  # `Ecto.MultipleResultsError` on a duplicate row for one path, exactly the
  # data anomaly (two builds of the scanner, or a scanner racing this
  # coordinator) that stranded a run before `list_media_files_by_relative_path/3`
  # was written for this same "does it already exist" check. Any row at all --
  # active or trashed -- means the path is owned and phase 1 has nothing to do
  # with it.
  defp owned_path?(library_path_id, relative_path) do
    library_path_id
    |> Library.list_media_files_by_relative_path(relative_path, include_trashed: true)
    |> Enum.any?()
  end

  # `size`/`mtime`/`parsed_info`/`media_type` are refreshed on every scan --
  # they are derived from the file and the path alone, never from a match, so
  # overwriting them is always safe and keeps them current if the file on disk
  # changed. `discovered_at` is the one exception that is NOT refreshed: it is
  # first-seen time, so an existing candidate's is carried forward.
  #
  # `dismissed_at` never appears in these attrs, in either branch: leaving it
  # out of the params `ImportCandidate.changeset/2` casts is what preserves a
  # human's dismissal across a rescan (`ImportCandidates.upsert/1`'s own
  # contract). The match/retry fields (`provider_type`, `provider_id`,
  # `title`, `year`, `confidence`, `attempts`, `last_error`, `next_retry_at`)
  # are preserved the same way -- left out of the attrs -- unless the file's
  # size or mtime actually changed on disk, in which case they are explicitly
  # cleared: a match cached against the old bytes is not trustworthy evidence
  # about the new ones, and phase 2 has to re-earn it.
  defp candidate_scan_attrs(file_info, library_path, relative_path, existing, parsed) do
    mtime = DateTime.truncate(file_info.modified_at, :second)
    anchor = PathAnchor.anchor_for(file_info.path, library_path.path)

    base = %{
      library_path_id: library_path.id,
      relative_path: relative_path,
      anchor_key: anchor.cluster_key,
      size: file_info.size,
      mtime: mtime,
      media_type: to_string(parsed.type),
      parsed_info: scan_parsed_info(parsed),
      discovered_at: existing_discovered_at(existing)
    }

    if existing && content_changed?(existing, file_info.size, mtime) do
      Map.merge(base, %{
        provider_type: nil,
        provider_id: nil,
        title: nil,
        year: nil,
        confidence: nil,
        attempts: 0,
        last_error: nil,
        next_retry_at: nil
      })
    else
      base
    end
  end

  defp existing_discovered_at(nil), do: DateTime.utc_now() |> DateTime.truncate(:second)
  defp existing_discovered_at(existing), do: existing.discovered_at

  defp content_changed?(existing, size, mtime) do
    existing.size != size or mtime_differs?(existing.mtime, mtime)
  end

  # A missing stored mtime (a candidate written by a path that never set it,
  # such as `ImportCandidates.demote_episode_files/1`) means there is nothing
  # to compare against, not proof that the file changed -- treating it as a
  # change would clear a demoted candidate's deliberately preserved provider
  # identity the moment a later scan revisits its path. The scanned mtime is
  # always present.
  defp mtime_differs?(nil, _mtime), do: false
  defp mtime_differs?(a, b), do: DateTime.compare(a, b) != :eq

  defp scan_parsed_info(parsed) do
    %{
      "type" => to_string(parsed.type),
      "season" => parsed.season,
      "episodes" => parsed.episodes || [],
      "is_sample" => parsed.is_sample || false,
      "is_trailer" => parsed.is_trailer || false,
      "is_extra" => parsed.is_extra || false,
      "bare_episode" => bare_episode?(parsed)
    }
  end

  # A bare number (`027 - Title.mp4`) may be absolute anime numbering rather
  # than the season's own episode number; promotion resolves it either way.
  defp bare_episode?(%{engine_flags: %{bare_episode_number: true}}), do: true
  defp bare_episode?(_parsed), do: false
end
