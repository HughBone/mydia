defmodule Mydia.ImportRepair do
  @moduledoc "Inspect and repair individual imports through the existing inbox and download workflows."
  import Ecto.Query

  alias Mydia.{Downloads, ImportCandidates, Metadata, Repo}
  alias Mydia.Downloads.Download
  alias Mydia.ImportCandidates.{QueueErrors, Store}
  alias Mydia.Library.{CandidatePromotion, ImportCandidate, ImportFolder, ImportRun, ImportRuns}
  alias Mydia.Settings.LibraryPath

  @page_size 50

  def call("list_libraries", _, _) do
    libraries =
      for library <- Repo.all(libraries()) do
        latest = ImportRuns.last_import_run(library.id)

        library
        |> Map.take(~w(id name path type tv_metadata_source)a)
        |> Map.put(:latest_scan, latest && scan_info(latest))
      end

    {:ok, %{libraries: libraries}}
  end

  def call("scan_library", args, user) do
    with {:ok, library} <- library(args["library_id"]),
         {:ok, _} <- ImportFolder.resolve(library.path, args["folder"]),
         {:ok, run} <-
           ImportRuns.start_scan(library, user && user.id, args["folder"], follow_symlinks: false) do
      {:ok, scan_info(run)}
    else
      {:error, :invalid_import_folder} ->
        {:error, "Use an existing relative directory without symlinks, trash or traversal."}

      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      _ ->
        {:error, "Could not enqueue scan. Check list_libraries for an active run."}
    end
  end

  def call("scan_status", args, _) do
    case ImportRuns.get_import_run(args["run_id"]) do
      nil -> {:error, "Scan not found."}
      run -> {:ok, scan_info(run)}
    end
  end

  def call("list_candidates", args, _) do
    with {:ok, library} <- library(args["library_id"]) do
      ImportCandidate
      |> where([c], c.library_path_id == ^library.id and is_nil(c.dismissed_at))
      |> ImportFolder.restrict(args["folder"])
      |> page(args, &candidate_info/1)
    end
  end

  def call("search_matches", args, _) do
    with {:ok, c} <- candidate(args),
         {:ok, provider} <- provider(c, args["provider"] || default_provider(c)) do
      type = if c.media_type == "tv_show", do: :tv_show, else: :movie

      case Metadata.search(Metadata.default_relay_config(), args["query"],
             media_type: type,
             provider: provider
           ) do
        {:ok, results} ->
          {:ok,
           %{
             matches:
               results
               |> Enum.take(20)
               |> Enum.map(&search_result/1)
           }}

        {:error, _} ->
          {:error, "Metadata search failed. Check the relay and retry."}
      end
    end
  end

  def call("set_episode", args, _) do
    with {:ok, c} <- candidate(args),
         true <- c.media_type == "tv_show",
         {:ok, updated} <-
           ImportCandidates.update_member_episode(c.id, args["season"], args["episode"]) do
      {:ok, candidate_info(updated)}
    else
      false -> {:error, "Only TV candidates have episode numbers."}
      {:error, reason} when is_binary(reason) -> {:error, reason}
      _ -> {:error, "Episode update failed. Refresh list_candidates."}
    end
  end

  def call("import_candidate", args, _) do
    with {:ok, c} <- candidate(args),
         {:ok, match} <- selected_match(c, args),
         :ok <- check_file(c),
         {:ok, %{media_files: [file]}} <-
           CandidatePromotion.promote_group([c], match, allow_episode_creation: true) do
      Store.broadcast(c.library_path_id)

      {:ok,
       %{
         status: "imported",
         file: Map.take(file, ~w(id library_path_id relative_path media_item_id episode_id)a)
       }}
    else
      {:error, reason} -> {:error, failure(reason)}
    end
  end

  def call("list_download_problems", args, _) do
    problems() |> page(args, &download_info/1)
  end

  def call("download_status", args, _) do
    case Repo.get(Download, args["download_id"]) do
      nil -> {:error, "Download not found."}
      download -> with_job(download, args["job_id"])
    end
  end

  def call("download_files", args, _) do
    with {:ok, download, listing} <- file_listing(args) do
      {:ok, Map.put(listing, :title, download.media_item.title)}
    end
  end

  def call("map_download_files", args, _) do
    with {:ok, download, listing} <- file_listing(args),
         :ok <- validate_mappings(listing, args["mappings"]) do
      case Downloads.Queue.Rematch.enqueue_mappings(download, args["mappings"]) do
        {:ok, %{conflict?: true}} ->
          {:error,
           "An import job is already active. Check download_status before submitting mappings again."}

        {:ok, job} ->
          {:ok, queued(download, job)}

        {:error, _} ->
          {:error, "Could not queue file mappings."}
      end
    end
  end

  def call("retry_download_import", args, _) do
    Repo.transaction(fn ->
      with %Download{imported_at: nil, completed_at: completed} = download
           when not is_nil(completed) <- Repo.get(problems(), args["download_id"]),
           {:ok, %{conflict?: false} = job} <- Downloads.requeue_import(download) do
        queued(download, job)
      else
        {:ok, %{conflict?: true}} ->
          Repo.rollback("An import job is already active. Check download_status.")

        nil ->
          Repo.rollback("No failed import for this download. Check download_status.")

        _ ->
          Repo.rollback("Could not enqueue download import.")
      end
    end)
  end

  defp queued(download, job), do: %{status: "queued", download_id: download.id, job_id: job.id}

  defp with_job(download, nil), do: {:ok, download_info(download)}

  defp with_job(%Download{id: id} = download, job_id) do
    case Repo.get(Oban.Job, job_id) do
      %Oban.Job{worker: "Mydia.Jobs.MediaImport", args: %{"download_id" => ^id}} = job ->
        {:ok,
         Map.put(
           download_info(download),
           :job,
           Map.take(job, ~w(id state attempt scheduled_at completed_at)a)
         )}

      nil ->
        {:ok, Map.put(download_info(download), :job, nil)}

      _ ->
        {:error, "Job does not belong to this download import."}
    end
  end

  defp search_result(result) do
    result
    |> Map.take(~w(provider_id title year media_type)a)
    |> Map.put(:provider, if(result.provider == :tvdb, do: :tvdb, else: :tmdb))
  end

  defp libraries do
    types = ImportRun.importable_types()
    where(LibraryPath, [l], l.type in ^types and (is_nil(l.disabled) or not l.disabled))
  end

  defp library(id) do
    case Repo.get(libraries(), id) do
      nil -> {:error, "No enabled movie, TV or anime library with that ID."}
      library -> {:ok, library}
    end
  end

  defp candidate(args) do
    with %ImportCandidate{dismissed_at: nil, queued_op: nil} = c <-
           Repo.get(ImportCandidate, args["candidate_id"]),
         {:ok, library} <- library(c.library_path_id) do
      {:ok, %{c | library_path: library}}
    else
      _ -> {:error, "Candidate unavailable, dismissed or queued. Refresh list_candidates."}
    end
  end

  defp check_file(c) do
    parent = Path.dirname(c.relative_path)
    folder = if parent != ".", do: parent

    with {:ok, dir} <- ImportFolder.resolve(c.library_path.path, folder),
         {:ok, %File.Stat{type: :regular, size: size, mtime: mtime}} <-
           File.lstat(Path.join(dir, Path.basename(c.relative_path)), time: :posix),
         true <- is_nil(c.size) or c.size == size,
         true <- is_nil(c.mtime) or DateTime.to_unix(c.mtime) == mtime do
      :ok
    else
      false -> {:error, "File changed. Rescan before importing."}
      _ -> {:error, "File missing, inaccessible or symlinked. Check the library mount."}
    end
  end

  defp default_provider(%{media_type: "tv_show"} = c),
    do: to_string(c.library_path.tv_metadata_source || :tvdb)

  defp default_provider(_), do: "tmdb"
  defp provider(_, "tmdb"), do: {:ok, :tmdb}
  defp provider(%{media_type: "tv_show"}, "tvdb"), do: {:ok, :tvdb}
  defp provider(_, _), do: {:error, "Use TMDB for movies."}

  defp selected_match(c, %{"provider" => name, "provider_id" => id}) do
    with {:ok, source} <- provider(c, name) do
      {:ok, %{ImportCandidate.to_match(c) | provider_type: source, provider_id: id}}
    end
  end

  defp selected_match(_, args)
       when is_map_key(args, "provider") or is_map_key(args, "provider_id"),
       do: {:error, "Supply both provider and provider_id."}

  defp selected_match(%{provider_id: id, provider_type: name} = c, _)
       when is_binary(id) and name in ["tmdb", "tvdb"], do: {:ok, ImportCandidate.to_match(c)}

  defp selected_match(_, _),
    do: {:error, "No provider match. Use search_matches and supply provider and provider_id."}

  defp failure(message) when is_binary(message), do: message

  defp failure({:no_file_imported, [{candidate, reason} | _]}),
    do: QueueErrors.file_message(reason, candidate)

  defp failure({:metadata_fetch_failed, %Metadata.Provider.Error{type: type}}),
    do: "Metadata lookup failed (#{type}). Verify the provider ID and relay availability."

  defp failure({:metadata_fetch_failed, _}),
    do: "Could not fetch title details. Verify the provider ID and relay availability."

  defp failure(%Ecto.Changeset{} = changeset), do: QueueErrors.message(changeset)
  defp failure({reason, _}) when is_atom(reason), do: Atom.to_string(reason)
  defp failure(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp failure(_), do: "Import failed. Refresh the candidate and check server logs."

  defp problems do
    from d in Download,
      where:
        is_nil(d.removal_requested_at) and
          (d.match_status == "unresolved_files" or
             (is_nil(d.imported_at) and
                (not is_nil(d.import_failed_at) or not is_nil(d.import_last_error))))
  end

  defp file_listing(args) do
    with %Download{media_item: %{type: type} = item} = download <-
           problems() |> preload(:media_item) |> Repo.get(args["download_id"]),
         {:ok, source, files} <- Downloads.ImportCandidates.load(download) do
      episodes =
        if type == "tv_show" do
          Mydia.Media.list_episodes(Mydia.Accounts.Scope.system(), item.id)
          |> Enum.map(&Map.take(&1, ~w(id season_number episode_number title)a))
        else
          []
        end

      {:ok, download, %{source: source, files: files, media_type: type, episodes: episodes}}
    else
      _ -> {:error, "No file listing for this download. Check download_status."}
    end
  end

  defp validate_mappings(listing, mappings) do
    available = listing.files |> Enum.reject(& &1["missing"]) |> MapSet.new(& &1["path"])
    episodes = MapSet.new(listing.episodes, & &1.id)
    paths = MapSet.new(mappings, & &1["path"])

    cond do
      MapSet.size(paths) != length(mappings) or not MapSet.subset?(paths, available) ->
        {:error, "Use each available path from download_files at most once."}

      not Enum.all?(mappings, &valid_target?(&1, listing.media_type, episodes)) ->
        {:error,
         "Select an episode from this show for each TV file, or omit episode_id for movies."}

      true ->
        :ok
    end
  end

  defp valid_target?(mapping, "movie", _), do: is_nil(mapping["episode_id"])

  defp valid_target?(mapping, "tv_show", episodes),
    do: MapSet.member?(episodes, mapping["episode_id"])

  defp valid_target?(_, _, _), do: false

  defp page(query, args, format) do
    query = if id = args["after_id"], do: where(query, [row], row.id > ^id), else: query

    {rows, rest} =
      query |> order_by(:id) |> limit(^(@page_size + 1)) |> Repo.all() |> Enum.split(@page_size)

    cursor = if rest != [], do: List.last(rows).id
    {:ok, %{items: Enum.map(rows, format), next_after_id: cursor}}
  end

  defp scan_info(run),
    do:
      Map.take(
        run,
        ~w(id library_path_id status phase files_discovered files_matched files_linked current_file error started_at finished_at)a
      )

  defp candidate_info(c) do
    c
    |> Map.take(
      ~w(id library_path_id relative_path anchor_key size media_type parsed_info title year provider_type provider_id confidence attempts last_error queue_error queued_op next_retry_at)a
    )
    |> Map.put(
      :reason,
      c.queue_error || c.last_error ||
        if(c.provider_id, do: "Awaiting review", else: "No match yet")
    )
  end

  defp download_info(d) do
    status =
      cond do
        d.match_status == "unresolved_files" -> "unresolved_files"
        d.imported_at -> "imported"
        d.import_next_retry_at -> "retrying"
        d.import_failed_at -> "failed"
        d.import_last_error -> "stalled"
        true -> "pending"
      end

    d
    |> Map.take(
      ~w(id title match_status completed_at imported_at import_last_error import_failure_reason import_reported_path import_retry_count import_next_retry_at import_failed_at path_mapping_remote_prefix path_mapping_local_prefix)a
    )
    |> Map.put(:status, status)
  end
end
