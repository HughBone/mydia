defmodule Mydia.ImportCandidates.EpisodeOrder do
  @moduledoc """
  Fills in episode numbers the filename parser could not find, from the order
  the files sort in.

  A season folder whose files are named in episode order but carry no episode
  number (`Show.S02.Dual.Audio.Bluray.mkv`) would otherwise leave every such
  file at `S02E--` for someone to number by hand. Within one anchor and one
  season, an unnumbered file gets the number after the previous file's in
  natural filename order (so `Ep 2` sorts before `Ep 10`), skipping any number
  another file of that season already holds. The first unnumbered file in a
  season with nothing numbered before it starts at 1.

  An inferred number is stamped `"episode_source" => "order"` so the review
  page can show it as a guess. A number a person typed (or cleared) is stamped
  `"manual"` by `Edits.update_member_episode/3` and is never overwritten. A
  rescan rewrites `parsed_info` from the filename, which drops both stamps, and
  the next pass infers again.

  A file with no season either takes the anchor's only season, when every
  numbered file in it agrees on one, or is left alone.
  """

  import Ecto.Query

  alias Mydia.ImportCandidates.Review
  alias Mydia.Library.ImportCandidate
  alias Mydia.Repo

  @source_key "episode_source"

  @doc """
  Infers missing episode numbers for one anchor's pending TV candidates and
  persists them. Returns how many candidates changed.
  """
  @spec fill_anchor(binary(), String.t()) :: non_neg_integer()
  def fill_anchor(library_path_id, anchor_key) do
    library_path_id
    |> Review.load_all_members(anchor_key)
    |> Enum.filter(&pending_tv?/1)
    |> persist()
  end

  @doc """
  Infers missing episode numbers across every pending TV candidate of a
  library path. Run once a scan has written its candidates.
  """
  @spec fill_library(binary()) :: non_neg_integer()
  def fill_library(library_path_id, folder \\ nil) do
    ImportCandidate
    |> where([c], c.library_path_id == ^library_path_id)
    |> where([c], is_nil(c.dismissed_at) and is_nil(c.queued_op))
    |> Mydia.Library.ImportFolder.restrict(folder)
    |> where([c], c.media_type == "tv_show")
    |> Repo.all()
    |> Enum.group_by(& &1.anchor_key)
    |> Enum.map(fn {_anchor, candidates} -> persist(candidates) end)
    |> Enum.sum()
  end

  @doc """
  The candidates of one anchor whose `parsed_info` the inference would change,
  each paired with its new `parsed_info`. Pure: reads nothing, writes nothing.
  """
  @spec infer([ImportCandidate.t()]) :: [{ImportCandidate.t(), map()}]
  def infer(candidates) do
    eligible = Enum.reject(candidates, &extra?/1)
    default_season = only_season(eligible)

    eligible
    |> Enum.group_by(&(season(&1) || default_season))
    |> Enum.reject(fn {season, _} -> is_nil(season) end)
    |> Enum.flat_map(fn {season, members} -> infer_season(season, members) end)
  end

  defp persist(candidates) do
    candidates
    |> infer()
    |> Enum.count(fn {candidate, parsed_info} ->
      match?(
        {:ok, _},
        candidate |> ImportCandidate.changeset(%{parsed_info: parsed_info}) |> Repo.update()
      )
    end)
  end

  defp infer_season(season, members) do
    taken = members |> Enum.flat_map(&episodes/1) |> MapSet.new()

    {changes, _last, _taken} =
      members
      |> Enum.sort_by(&natural_key(&1.relative_path))
      |> Enum.reduce({[], 0, taken}, fn candidate, {changes, last, taken} ->
        case episodes(candidate) do
          [] ->
            if manual?(candidate) do
              {changes, last, taken}
            else
              number = next_free(last + 1, taken)
              info = inferred_info(candidate, season, number)
              {[{candidate, info} | changes], number, MapSet.put(taken, number)}
            end

          numbers ->
            {changes, Enum.max(numbers), taken}
        end
      end)

    Enum.reverse(changes)
  end

  defp next_free(n, taken) do
    if MapSet.member?(taken, n), do: next_free(n + 1, taken), else: n
  end

  defp inferred_info(candidate, season, number) do
    (candidate.parsed_info || %{})
    |> Map.put("season", season)
    |> Map.put("episodes", [number])
    |> Map.put(@source_key, "order")
  end

  defp only_season(candidates) do
    case candidates |> Enum.map(&season/1) |> Enum.reject(&is_nil/1) |> Enum.uniq() do
      [season] -> season
      _ -> nil
    end
  end

  defp pending_tv?(%ImportCandidate{queued_op: nil, media_type: "tv_show"}), do: true
  defp pending_tv?(_candidate), do: false

  defp extra?(candidate) do
    info = candidate.parsed_info || %{}
    info["is_extra"] == true or info["is_sample"] == true or info["is_trailer"] == true
  end

  defp manual?(candidate), do: (candidate.parsed_info || %{})[@source_key] == "manual"

  defp season(candidate) do
    case (candidate.parsed_info || %{})["season"] do
      n when is_integer(n) -> n
      _ -> nil
    end
  end

  defp episodes(candidate) do
    case (candidate.parsed_info || %{})["episodes"] do
      list when is_list(list) -> Enum.filter(list, &is_integer/1)
      _ -> []
    end
  end

  # Digit runs compare as integers, so `Ep 2` sorts before `Ep 10`. Erlang
  # orders every integer before every binary, which keeps mixed lists total.
  defp natural_key(path) do
    ~r/(\d+)/
    |> Regex.split(String.downcase(path || ""), include_captures: true, trim: true)
    |> Enum.map(fn part ->
      case Integer.parse(part) do
        {n, ""} -> n
        _ -> part
      end
    end)
  end
end
