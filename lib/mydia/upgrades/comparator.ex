defmodule Mydia.Upgrades.Comparator do
  @moduledoc """
  Scores files on disk against their quality profile with
  `QualityProfile.score_media_file/2`: the **cutoff** test asks "is this good
  enough yet?", and `clears_margin?/2` decides whether one file beats another
  by enough to count.

  Files are normalized through `Mydia.Quality.Attrs` first.

  `ReleaseRanker` is deliberately not used here. It answers "which candidate is
  best", mixing in seeders and indexer priority, which is a different question
  and a different scale.
  """

  alias Mydia.Library.MediaFile
  alias Mydia.Quality.Attrs
  alias Mydia.Settings.QualityProfile

  @doc """
  Scores an analyzed file against its profile.

  Returns `{:error, :unscorable}` when the file has never been analyzed or the
  profile carries no quality standards. Both cases would otherwise score 0.0 and
  read as the worst possible file.
  """
  @spec score_file(MediaFile.t(), QualityProfile.t(), :movie | :episode) ::
          {:ok, float()} | {:error, :unscorable}
  # This clause is intentionally permissive on `profile`'s shape (any second
  # argument, not just `%QualityProfile{}`), matching the pre-refactor
  # behavior byte-for-byte: an unanalyzed file is unscorable regardless of
  # what the profile looks like, and callers may pass `profile` through to
  # this function unguarded. Collapsing this into the general
  # clause (requiring `%QualityProfile{} = profile`) would turn a nil profile
  # + unanalyzed file from a graceful `{:error, :unscorable}` into a
  # `FunctionClauseError` — a real regression caught in review (Task 10
  # finding 4). Keep this clause standalone.
  def score_file(%MediaFile{analyzed_at: nil}, _profile, _media_type),
    do: {:error, :unscorable}

  def score_file(%MediaFile{} = file, %QualityProfile{} = profile, media_type) do
    case score_file_with_breakdown(file, profile, media_type) do
      {:ok, %{score: score}} -> {:ok, score}
      {:error, :unscorable} = error -> error
    end
  end

  @doc """
  Like `score_file/3`, but also returns the per-dimension breakdown
  (`QualityProfile.score_media_file/2`'s `:breakdown` map) alongside the
  score. `score_file/3` is a thin wrapper around this function — this is the
  single source of truth for "is this file even analyzable against this
  profile" (the two guard clauses below).

  Added for `Mydia.Upgrades.finalize_upgrade/1` (Task 10), which records the
  per-dimension breakdown of both files in the activity trail so it can
  answer *why* a replacement decision was made, not just that one was made.
  """
  @spec score_file_with_breakdown(MediaFile.t(), QualityProfile.t(), :movie | :episode) ::
          {:ok, %{score: float(), breakdown: map()}} | {:error, :unscorable}
  def score_file_with_breakdown(%MediaFile{analyzed_at: nil}, _profile, _media_type),
    do: {:error, :unscorable}

  def score_file_with_breakdown(_file, %QualityProfile{quality_standards: nil}, _media_type),
    do: {:error, :unscorable}

  def score_file_with_breakdown(%MediaFile{} = file, %QualityProfile{} = profile, media_type) do
    attrs = Attrs.from_media_file(file, media_type)

    %{score: score, breakdown: breakdown} =
      QualityProfile.score_media_file(profile, compact(attrs))

    {:ok, %{score: score, breakdown: breakdown}}
  end

  @doc """
  Whether a score delta counts as a genuine upgrade under `profile`'s margin.

  The sole authority on that question, used by
  `Mydia.Upgrades.finalize_upgrade/1`.

  A margin of 0 - or nil, which an older profile export can still leave behind
  - means "any genuine improvement", **not** "no improvement at all". A plain
  `delta >= margin` accepts a delta of exactly 0.0: an identical-quality
  file would replace the current one, the replacement scores the
  same, and the item is eligible again tomorrow. That is a permanent daily
  churn loop the blacklist cannot break, because the gate passes rather than
  rejecting.
  """
  @spec clears_margin?(float(), QualityProfile.t()) :: boolean()
  def clears_margin?(delta, %QualityProfile{min_upgrade_margin: margin})
      when is_integer(margin) and margin > 0,
      do: delta >= margin

  def clears_margin?(delta, %QualityProfile{}), do: delta > 0

  # score_media_file/2 branches on key presence, not on nil values, so a nil
  # entry must be dropped rather than passed through.
  defp compact(attrs) do
    attrs
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end
end
