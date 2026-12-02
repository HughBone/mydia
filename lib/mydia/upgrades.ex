defmodule Mydia.Upgrades do
  @moduledoc """
  Resolves imports that supersede an existing file.

  Mydia never searches for replacements on its own: monitoring only fetches
  media that is missing. What remains here settles a download that was grabbed
  as a replacement for a file already on disk (`finalize_upgrade/1`), keeping
  whichever of the two files is better and trashing the other.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Mydia.Downloads.Blacklists
  alias Mydia.Downloads.Download
  alias Mydia.Events
  alias Mydia.Indexers.QualityProfileResolver
  alias Mydia.Indexers.ReleaseLanguages
  alias Mydia.Library
  alias Mydia.Library.MediaFile
  alias Mydia.Library.Structs.FileMetadata
  alias Mydia.Media.{AudioLanguagePolicy, Episode, MediaItem}
  alias Mydia.Metadata.LanguageCode
  alias Mydia.Repo
  alias Mydia.Settings.QualityProfile
  alias Mydia.Upgrades.{Comparator, FileLanguages}

  @doc """
  The audio language policy the upgrade pipeline judges `media_item` by.

  It is `AudioLanguagePolicy.effective/2` (same options), with two additions for
  the server default, both ranked after the configured download languages.

  English is always acceptable. So under the default `"original"` an
  English-only copy of a Japanese show is not replaced for language, and a
  release in a third language can never replace it.

  TMDB's spoken languages are acceptable too, after English, when they do not
  include the item's original language. Metadata that contradicts itself that
  way cannot be trusted to say which language is original, so a file in any
  spoken language stays. When the original is spoken it is trusted, because
  TMDB also lists incidental dialogue as spoken, and a dub in one of those
  languages is still replaced.

  A show's own choice is a request and is used as is. Ranking of new grabs does
  not use this; it reads `AudioLanguagePolicy.effective/2` directly.
  """
  @spec upgrade_policy(MediaItem.t(), keyword()) :: AudioLanguagePolicy.t()
  def upgrade_policy(%MediaItem{} = media_item, opts \\ []) do
    case AudioLanguagePolicy.effective(media_item, opts) do
      %AudioLanguagePolicy{source: :server, languages: [_ | _] = languages} = policy ->
        spoken = mismatched_spoken_languages(media_item, policy)
        %{policy | languages: Enum.uniq(languages ++ ["en"] ++ spoken)}

      policy ->
        policy
    end
  end

  # The item's canonical spoken languages when its original language is known
  # and not among them, otherwise none. The policy's original_language is
  # already canonical (AudioLanguagePolicy.new/3), so both sides compare alike.
  defp mismatched_spoken_languages(_media_item, %AudioLanguagePolicy{original_language: nil}),
    do: []

  defp mismatched_spoken_languages(%MediaItem{metadata: metadata}, %AudioLanguagePolicy{
         original_language: original
       }) do
    spoken =
      metadata
      |> LanguageCode.spoken_languages_from()
      |> Enum.map(&LanguageCode.canonical/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    if original in spoken, do: [], else: spoken
  end

  @doc """
  Returns the id of the current best analyzed, untrashed file for a movie
  (`media_item_id`) or an episode (`episode_id`) — the same "current file"
  definition `finalize_upgrade/1` uses, scored against the parent show's
  resolved quality profile.

  Exactly one of the two arguments is expected to be non-nil; the id-less
  side is ignored. Returns `nil` when there is nothing scorable: no file at
  all, no file that survives the analyzed/untrashed filter, or no quality
  profile resolves for the parent media item.

  Used by `Mydia.Jobs.MediaImport` to resolve what a newly imported upgrade
  file supersedes — a season pack carries only one
  `"upgrade_target_media_file_id"` on the download, but each episode it
  delivers must supersede its own prior file, not that single shared id.
  """
  @spec current_best_file_id(binary() | nil, binary() | nil) :: binary() | nil
  def current_best_file_id(media_item_id, nil) when is_binary(media_item_id) do
    with %MediaItem{} = media_item <- Repo.get(MediaItem, media_item_id),
         profile when not is_nil(profile) <- QualityProfileResolver.resolve(media_item),
         {file, _score} <-
           media_item_id |> files_for_media_item() |> best_file(profile, :movie) do
      file.id
    else
      _ -> nil
    end
  end

  def current_best_file_id(nil, episode_id) when is_binary(episode_id) do
    with %Episode{} = episode <- Repo.get(Episode, episode_id),
         episode <- Repo.preload(episode, :media_item),
         profile when not is_nil(profile) <- QualityProfileResolver.resolve(episode.media_item),
         {file, _score} <-
           episode_id |> files_for_episode() |> best_file(profile, :episode) do
      file.id
    else
      _ -> nil
    end
  end

  def current_best_file_id(_media_item_id, _episode_id), do: nil

  @doc """
  Resolves the outcome of a completed automatic-upgrade import (Task 10).

  Called once the just-imported file's own analysis lands — see
  `Mydia.Library.apply_analysis/2`'s success path and
  `Mydia.Jobs.UpgradeFinalize`, which enqueues this the moment a file with a
  non-nil `supersedes_media_file_id` finishes analysis. That is the first
  moment the new file can be scored, and therefore the first moment this
  decision can be made.

  Scores the file at `media_file_id` and the file it claims to supersede
  against the *same* resolved profile — never two different profiles, which
  would make the comparison meaningless — via
  `Comparator.score_file_with_breakdown/3`, then picks exactly one of five
  outcomes:

    * `{:ok, :upgraded}` — the new file's on-disk audio ranks better under
      `upgrade_policy/2`, or the ranks tie, the profile allows upgrades and
      it cleared `min_upgrade_margin` (via `Comparator.clears_margin?/2`,
      which treats an exact tie as *not* an upgrade even at margin 0). The
      old file is trashed (`Library.trash_media_file/1` — never a hard
      delete, so a wrong call stays recoverable for the trash retention
      window; the file itself moves off the library path into the trash
      directory, see `Mydia.Library.TrashStore`), `Events.file_upgraded/4`
      records both scores and the per-dimension breakdown delta, and the
      pointer is cleared.
    * `{:ok, :rejected}` — its audio ranks worse, or the ranks tie and it did
      not clear the margin (or the profile no longer allows upgrades). The
      *new* file is trashed instead. Unless it came from a season pack, its
      originating release is also blacklisted (`Downloads.Blacklists`) so the
      next sweep doesn't grab the same lying release tomorrow; a season pack
      is left grabbable, because an above-cutoff episode inside a pack is
      *designed* to fail this gate and blacklisting would burn a release
      that legitimately upgraded the rest of the season.
      `Events.upgrade_rejected/5` records the trail (including whether the
      release was blacklisted), and the pointer is cleared.
    * `{:ok, :orphaned}` — the file the new one claims to supersede is gone:
      trashed by something else between grab and finalize (a hard delete
      instead nilifies the pointer at the DB level via `on_delete:
      :nilify_all`, which lands on `:noop` before this function's logic
      even runs — see the migration). The pointer is cleared and the new
      file is kept as an ordinary import.
    * `{:ok, :noop}` — nothing to do. `supersedes_media_file_id` was
      already nil (already finalized, or the file was never an upgrade
      import), or the new file has itself been trashed by something else in
      the window between analysis landing and this job running (an
      operator action, a re-scan, or a prior partially-failed run of this
      same job) — a trashed new file can never win the comparison, and
      scoring it as live would risk trashing the old file too, leaving zero
      active copies. The pointer is cleared either way.
    * `{:ok, :unscorable}` — the comparison itself could not be scored: no
      quality profile resolves (deleted, or the file is attached to
      neither a media item nor an episode) or one of the two files failed
      `Comparator.score_file_with_breakdown/3`. These conditions are
      permanent, not transient, so retrying would only strand the pointer
      forever with both files left active. The pointer is cleared, an
      operator-visible `Events.job_failed/3` event is recorded, and both
      files are left as ordinary imports.

  A new file with untagged audio is ranked by the languages its release title
  names. Events carry `"reason": "language"` when the ranks differed,
  `"quality"` otherwise.

  Every terminal branch clears the pointer — that, not the worker's
  `unique` constraint, is what makes re-running this on an already-processed
  file safe: a second call always lands on `{:ok, :noop}`.

  Every terminal branch that trashes a file can also fail: the file has to
  physically leave the library path, and a move that fails must not leave a
  row marked trashed. `{:error, reason}` propagates to
  `Mydia.Jobs.UpgradeFinalize`, which lets Oban retry - correct, since a
  failed move is usually transient (full disk, a permissions blip).
  """
  @spec finalize_upgrade(binary()) ::
          {:ok, :upgraded | :rejected | :orphaned | :noop | :unscorable}
          | {:error, Ecto.Changeset.t() | term()}
  def finalize_upgrade(media_file_id) when is_binary(media_file_id) do
    case Repo.get(MediaFile, media_file_id) do
      nil ->
        {:ok, :noop}

      %MediaFile{supersedes_media_file_id: nil} ->
        {:ok, :noop}

      %MediaFile{trashed_at: trashed_at} = new_file when not is_nil(trashed_at) ->
        # Task 10 review finding 1 (CRITICAL): the new file itself may have
        # been trashed by something else — an operator action, a re-scan, a
        # cleanup — in the window between analysis landing and this job
        # running, or by a prior, partially-failed run of THIS job (trash
        # succeeded, clear_pointer did not, Oban retries). Scoring a trashed
        # file as a live candidate would let the upgrade branch trash the
        # *old* file too, leaving zero active copies for this episode/movie
        # until TrashCleanup permanently deletes both after the retention
        # window. A trashed new file can never win this comparison — clear
        # the pointer and stop before scoring anything.
        with {:ok, _} <- clear_pointer(new_file) do
          {:ok, :noop}
        end

      %MediaFile{} = new_file ->
        case superseded_file(new_file) do
          nil ->
            with {:ok, _} <- clear_pointer(new_file) do
              {:ok, :orphaned}
            end

          %MediaFile{} = old_file ->
            finalize_comparison(new_file, old_file)
        end
    end
  end

  # The file `new_file` claims to supersede, or nil when it is not there to
  # be compared against anymore — hard-deleted, or trashed by something else
  # (a manual cleanup, a re-scan) between the grab and this finalize.
  defp superseded_file(%MediaFile{supersedes_media_file_id: id}) do
    case Repo.get(MediaFile, id) do
      nil -> nil
      %MediaFile{trashed_at: nil} = old -> old
      %MediaFile{} -> nil
    end
  end

  defp finalize_comparison(new_file, old_file) do
    {media_type, media_item} = resolve_media_context(new_file)
    profile = media_item && QualityProfileResolver.resolve(media_item)

    case profile do
      nil ->
        # media_item itself may be nil here too — a dangling FK on
        # media_item_id/episode_id (the referenced row was hard-deleted), or
        # a media file attached to neither (a specialized-library file that
        # should never have carried a supersedes pointer in the first
        # place). Either way there is nothing to resolve a profile from.
        handle_unscorable(new_file, old_file, media_item, :no_quality_profile)

      %QualityProfile{} = profile ->
        finalize_scored_comparison(new_file, old_file, media_item, media_type, profile)
    end
  end

  defp finalize_scored_comparison(new_file, old_file, media_item, media_type, profile) do
    old_result = Comparator.score_file_with_breakdown(old_file, profile, media_type)
    new_result = Comparator.score_file_with_breakdown(new_file, profile, media_type)

    case {old_result, new_result} do
      {{:ok, %{score: old_score, breakdown: old_breakdown}},
       {:ok, %{score: new_score, breakdown: new_breakdown}}} ->
        delta = Float.round(new_score - old_score, 1)
        {language, language_fields} = language_comparison(new_file, old_file, media_item)

        comparison =
          Map.merge(
            %{
              old_score: old_score,
              new_score: new_score,
              delta: delta,
              old_breakdown: old_breakdown,
              new_breakdown: new_breakdown,
              breakdown_delta: breakdown_delta(old_breakdown, new_breakdown)
            },
            language_fields
          )

        if keep_new_file?(language, delta, profile) do
          apply_upgrade(new_file, old_file, media_item, comparison)
        else
          apply_rejection(new_file, old_file, media_item, comparison)
        end

      {{:error, :unscorable}, _} ->
        handle_unscorable(new_file, old_file, media_item, :old_file_unscorable)

      {_, {:error, :unscorable}} ->
        handle_unscorable(new_file, old_file, media_item, :new_file_unscorable)
    end
  end

  # Audio language decides first, under the preference in force now rather than
  # at grab time. A better rank keeps the new file and a worse one rejects it,
  # whatever the scores. Only a tie falls to the quality margin, and only while
  # the profile still allows quality upgrades. Comparator.clears_margin?/2 stays
  # the single authority on the margin, shared with Comparator.upgrade?/6 so
  # the gate that picks a candidate and the gate that accepts the imported file
  # cannot disagree about whether an exact tie counts (it does not).
  defp keep_new_file?(:better, _delta, _profile), do: true
  defp keep_new_file?(:worse, _delta, _profile), do: false

  defp keep_new_file?(:equal, delta, %QualityProfile{upgrades_allowed: allowed} = profile),
    do: allowed != false and Comparator.clears_margin?(delta, profile)

  defp language_comparison(new_file, old_file, media_item) do
    policy = upgrade_policy(media_item)
    old_languages = FileLanguages.detect(old_file)
    new_languages = new_file_languages(new_file, policy)
    verdict = compare_new_file_languages(policy, old_languages, new_languages)

    {verdict,
     %{
       reason: if(verdict == :equal, do: :quality, else: :language),
       old_audio_languages: FileLanguages.to_list(old_languages),
       new_audio_languages: audio_language_list(new_languages)
     }}
  end

  # A guessed title (ReleaseLanguages `assumed?: true`) is the same weaker
  # evidence Comparator.language_win?/4 already discounts at grab time: it
  # counts in the new file's favour only when the old file carries none of
  # the policy's languages, and never against it. Anywhere else an assumed
  # detection ranks as a tie, leaving the quality margin to decide, so
  # finalize never rejects or blacklists a file on a guess.
  defp compare_new_file_languages(policy, old_languages, {:assumed, languages}) do
    case FileLanguages.compare(policy, old_languages, {:known, languages}) do
      :better ->
        if FileLanguages.none_preferred?(policy, old_languages), do: :better, else: :equal

      _ ->
        :equal
    end
  end

  defp compare_new_file_languages(policy, old_languages, new_languages),
    do: FileLanguages.compare(policy, old_languages, new_languages)

  # ffprobe is the authority for the new file. When it tagged no audio
  # language, the title of the release the file came from is the best
  # evidence left. A guessed title only counts here where grab time would
  # also have trusted it (see compare_new_file_languages/3).
  defp new_file_languages(new_file, policy) do
    case FileLanguages.detect(new_file) do
      {:known, _languages} = known -> known
      :unknown -> title_languages(new_file, policy)
    end
  end

  defp title_languages(new_file, policy) do
    with download_id when is_binary(download_id) <- download_id_for(new_file),
         %Download{title: title} when is_binary(title) <- Repo.get(Download, download_id) do
      case ReleaseLanguages.detect(title, policy.original_language) do
        %ReleaseLanguages{assumed?: true, languages: languages} -> {:assumed, languages}
        %ReleaseLanguages{languages: languages} -> {:known, languages}
      end
    else
      _ -> :unknown
    end
  end

  defp audio_language_list({:assumed, languages}), do: languages
  defp audio_language_list(languages), do: FileLanguages.to_list(languages)

  # Task 10 review finding 3: the triggering conditions here (a quality
  # profile that got deleted or blanked out between grab and finalize, or a
  # media file with neither a media_item nor an episode) are permanent, not
  # transient — retrying the job five times and letting Oban discard it
  # would strand `supersedes_media_file_id` forever, leaving BOTH files
  # active and untrashed: a silent duplicate copy the library treats as two
  # ordinary files. This is a terminal outcome like the other three: clear
  # the pointer so the file settles as an ordinary import, and surface it as
  # an operator-visible `job.failed` event (Mydia.Events.job_failed/3)
  # rather than relying on someone noticing later.
  defp handle_unscorable(new_file, old_file, media_item, reason) do
    Logger.error(
      "Cannot finalize upgrade: unable to score the comparison — clearing the pointer and " <>
        "leaving both files as ordinary imports",
      media_file_id: new_file.id,
      superseded_media_file_id: old_file.id,
      reason: reason
    )

    Events.job_failed(
      "upgrade_finalize",
      "Could not score an automatic-upgrade comparison; left both files untouched",
      %{
        "media_file_id" => new_file.id,
        "superseded_media_file_id" => old_file.id,
        "media_item_id" => media_item && media_item.id,
        "reason" => to_string(reason)
      }
    )

    with {:ok, _} <- clear_pointer(new_file) do
      {:ok, :unscorable}
    end
  end

  defp resolve_media_context(%MediaFile{episode_id: episode_id}) when not is_nil(episode_id) do
    case Repo.get(Episode, episode_id) do
      nil -> {:episode, nil}
      episode -> {:episode, Repo.preload(episode, :media_item).media_item}
    end
  end

  defp resolve_media_context(%MediaFile{media_item_id: media_item_id})
       when not is_nil(media_item_id) do
    {:movie, Repo.get(MediaItem, media_item_id)}
  end

  defp resolve_media_context(%MediaFile{}), do: {nil, nil}

  defp apply_upgrade(new_file, old_file, media_item, comparison) do
    with {:ok, trashed_old} <- Library.trash_media_file(old_file, reason: :upgraded),
         {:ok, _new_file} <- clear_pointer(new_file) do
      Events.file_upgraded(new_file, trashed_old, media_item, comparison)
      {:ok, :upgraded}
    end
  end

  # Blacklist *before* clearing the pointer, not after (whole-branch review
  # finding 3). With the old order, a failed clear_pointer left the file
  # trashed with its pointer intact, and Oban's retry hit the trashed-new-file
  # guard in finalize_upgrade/1, returning {:ok, :noop} before blacklisting
  # ever ran. The lying release stayed grabbable and the whole
  # grab/import/reject cycle - a full download's bandwidth and disk - repeated
  # daily. Blacklists.add/5 upserts on (indexer, guid), so it is idempotent
  # and the reorder cannot make the data-safety story worse.
  defp apply_rejection(new_file, old_file, media_item, comparison) do
    with {:ok, trashed_new} <- Library.trash_media_file(new_file, reason: :upgrade_rejected) do
      blacklisted? = blacklist_release(trashed_new)

      with {:ok, _new_file} <- clear_pointer(trashed_new) do
        Events.upgrade_rejected(trashed_new, old_file, media_item, comparison, blacklisted?)
        {:ok, :rejected}
      end
    end
  end

  defp clear_pointer(%MediaFile{} = media_file) do
    media_file
    |> Ecto.Changeset.change(supersedes_media_file_id: nil)
    |> Repo.update()
  end

  # Per-profile-dimension delta (new - old), rounded the same way
  # Comparator.upgrade?/6 rounds its overall delta. Read by the activity
  # feed to answer *why* a replacement decision was made, not just report
  # the aggregate score change.
  defp breakdown_delta(old_breakdown, new_breakdown) do
    old_breakdown
    |> Map.keys()
    |> Kernel.++(Map.keys(new_breakdown))
    |> Enum.uniq()
    |> Map.new(fn dimension ->
      old_value = Map.get(old_breakdown, dimension, 0.0) || 0.0
      new_value = Map.get(new_breakdown, dimension, 0.0) || 0.0
      {dimension, Float.round(new_value - old_value, 1)}
    end)
  end

  # Blacklisting a rejected upgrade's release is not optional for a single
  # release: without it, the next sweep grabs the exact same lying release,
  # imports it, rejects it, and repeats forever. The (indexer, guid) pair is
  # reached by tracing new_file's
  # `metadata.extra["imported_from_download_id"]` (written by
  # `Mydia.Jobs.MediaImport` on every import) back to the `Download` row,
  # which always carries `indexer` and a `metadata["guid"]` — real, or a
  # deterministic fallback synthesized by
  # `Mydia.Downloads.Queue.build_download_metadata/1` when the indexer
  # didn't supply one. A failure to resolve either is logged loudly rather
  # than silently skipped, but does not block the rejection outcome:
  # blocking the whole job retrying forever on a permanently-missing
  # download record would be worse than a logged gap in the blacklist.
  #
  # Returns whether the release was actually blacklisted, so the activity
  # trail can say which of the two rejections this was.
  defp blacklist_release(new_file) do
    with download_id when is_binary(download_id) <- download_id_for(new_file),
         %Download{} = download <- Repo.get(Download, download_id) do
      maybe_blacklist_download(download, media_file_id: new_file.id)
    else
      _ ->
        Logger.error(
          "Could not blacklist rejected upgrade release: no traceable (indexer, guid) " <>
            "for the originating download",
          media_file_id: new_file.id
        )

        false
    end
  end

  # Whole-branch review finding 5: a rejection means one of two very
  # different things.
  #
  # For a single-episode or movie grab it means the release lied about its
  # contents, and blacklisting is the only thing that stops the sweep
  # re-grabbing it tomorrow.
  #
  # For a season pack it very often means nothing of the sort. By this
  # feature's own design an already-above-cutoff episode inside a grabbed
  # pack is *supposed* to fail the gate and have the pack's copy discarded,
  # so a pack that legitimately upgraded eight of ten episodes would be
  # blacklisted because the other two were already good enough. And
  # `reject_blacklisted/2` consults that blacklist on every search path, so
  # the release would also become permanently unavailable to the ordinary
  # missing-episode season search. Skip it: a pack that really is bad
  # simply fails the gate again, which costs a re-download rather than
  # permanently burning a good release.
  defp maybe_blacklist_download(%Download{} = download, log_metadata) do
    if season_pack?(download) do
      Logger.info(
        "Not blacklisting a season pack whose per-episode copy lost the upgrade comparison: " <>
          "a pack can legitimately upgrade some episodes and not others",
        Keyword.put(log_metadata, :download_id, download.id)
      )

      false
    else
      do_blacklist(download, log_metadata)
    end
  end

  @doc """
  Blacklists the release behind an upgrade grab whose import landed on the
  very file it was meant to replace: the release already on disk.

  That import creates no new file, so `finalize_upgrade/1` never runs and
  never rejects it. Without this, whatever made the release look like an
  upgrade (a misread language tag, say) holds again at the next sweep, which
  grabs it again, every night. Season packs are skipped for the reason
  `maybe_blacklist_download/2` gives. Returns whether it blacklisted.
  """
  @spec blacklist_redundant_upgrade(Download.t(), MediaFile.t()) :: boolean()
  def blacklist_redundant_upgrade(%Download{} = download, %MediaFile{} = target) do
    Logger.warning(
      "Upgrade grab imported onto the file it was meant to replace; blacklisting the release",
      media_file_id: target.id,
      download_id: download.id,
      title: download.title
    )

    maybe_blacklist_download(download, media_file_id: target.id)
  end

  defp season_pack?(%Download{metadata: metadata}) when is_map(metadata),
    do: metadata["season_pack"] == true

  defp season_pack?(%Download{}), do: false

  defp do_blacklist(%Download{} = download, log_metadata) do
    with {:ok, indexer, guid} <- Blacklists.extract_key(download) do
      title = download.title || "Unknown release"
      opts = Blacklists.download_ban_opts(download)

      case Blacklists.add(indexer, guid, title, "upgrade_rejected", opts) do
        {:ok, _row} ->
          true

        {:error, changeset} ->
          Logger.error(
            "Failed to blacklist rejected upgrade release",
            log_metadata ++ [download_id: download.id, errors: inspect(changeset.errors)]
          )

          false
      end
    else
      _ ->
        Logger.error(
          "Could not blacklist rejected upgrade release: no traceable (indexer, guid) " <>
            "for the originating download",
          log_metadata
        )

        false
    end
  end

  defp download_id_for(%MediaFile{metadata: %FileMetadata{extra: extra}}) when is_map(extra) do
    case extra["imported_from_download_id"] do
      id when is_binary(id) -> id
      _ -> nil
    end
  end

  defp download_id_for(%MediaFile{}), do: nil

  # "The current file" for the whole feature: the highest-scoring analyzed
  # untrashed file. Unanalyzed files are filtered out by the preload query
  # before scoring, never scored and discarded. The winning score is
  # returned alongside the file since scoring it again would be redundant.
  defp best_file(files, profile, media_type) when is_list(files) do
    files
    |> Enum.flat_map(fn file ->
      case Comparator.score_file(file, profile, media_type) do
        {:ok, score} -> [{score, file}]
        {:error, :unscorable} -> []
      end
    end)
    |> Enum.max_by(fn {score, _file} -> score end, fn -> nil end)
    |> case do
      nil -> nil
      {score, file} -> {file, score}
    end
  end

  defp best_file(_files, _profile, _media_type), do: nil

  defp analyzed_files_query do
    # is_nil(extra_kind) so a bonus feature is never scored and grabbed as an
    # "upgrade" of the movie it accompanies.
    from f in MediaFile,
      where: is_nil(f.trashed_at) and is_nil(f.extra_kind) and not is_nil(f.analyzed_at)
  end

  defp files_for_media_item(media_item_id) do
    analyzed_files_query()
    |> where([f], f.media_item_id == ^media_item_id)
    |> Repo.all()
  end

  defp files_for_episode(episode_id) do
    analyzed_files_query()
    |> where([f], f.episode_id == ^episode_id)
    |> Repo.all()
  end
end
