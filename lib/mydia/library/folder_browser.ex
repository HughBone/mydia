defmodule Mydia.Library.FolderBrowser do
  @moduledoc """
  Folder-by-folder view of a library for the "Find file" dialog.

  Lists the subfolders and video files of one folder in a library path that
  can hold the target (a movie `MediaItem` or an `Episode`). Each file says
  whether it can be attached right now:

    * `:attachable` - an import candidate with no queued operation, so
      `Mydia.Library.attach_candidate/2` will take its id;
    * `:owned` - some media file (trashed included) already holds the path;
    * `:busy` - a candidate exists but an import or delete is queued on it,
      or it was classified as the other media type;
    * `:unscanned` - on disk but not yet known to the scanner. A review scan
      (`Mydia.Library.start_review_scans/2`) makes it a candidate.

  Folders are addressed as `{library_path_id, relative_dir}` with `""` for
  the library root. A relative dir is only ever built by `child/2` and
  `parent/1` from a listing, never taken from the client.
  """

  import Ecto.Query

  alias Mydia.Library.{CandidateSuggestions, ImportCandidate, MediaFile, Scanner, Text}
  alias Mydia.Library.FolderBrowser.{Entry, Listing}
  alias Mydia.Media.{Episode, MediaItem}
  alias Mydia.Repo
  alias Mydia.Settings.LibraryPath
  alias Mydia.Storage
  alias Mydia.Storage.Location

  @folder_match_floor 0.85
  @season_dir ~r/^(season|series|s)[\s._-]*\d+$|^specials$/i

  @doc "Enabled library paths that can hold a file for the target."
  @spec libraries_for(MediaItem.t() | Episode.t()) :: [LibraryPath.t()]
  def libraries_for(target) do
    types = CandidateSuggestions.compatible_library_types(target)

    LibraryPath
    |> where([lp], lp.type in ^types and (lp.disabled == false or is_nil(lp.disabled)))
    |> order_by([lp], asc: lp.path)
    |> Repo.all()
  end

  @doc """
  Where the dialog should open: the title's own folder, from a file the page
  already has (season folders stepped out of), else from a suggested
  candidate, else a library-root folder named like the title, else the only
  library's root. `nil` means "pick a library".

  `media_item` is the page's item with `media_files` and `episodes:
  :media_files` (each with `:library_path_id`) preloaded.
  """
  @spec start_folder(MediaItem.t(), [LibraryPath.t()], [map()]) ::
          {term(), String.t()} | nil
  def start_folder(%MediaItem{} = media_item, libraries, suggestions) do
    ids = MapSet.new(libraries, & &1.id)

    known =
      media_item
      |> item_files()
      |> Enum.map(&{&1.library_path_id, &1.relative_path})
      |> Enum.concat(
        Enum.map(suggestions, &{&1.candidate.library_path_id, &1.candidate.relative_path})
      )
      |> Enum.find(fn {lp_id, rel} -> lp_id in ids and is_binary(rel) end)

    cond do
      known -> {elem(known, 0), title_dir(elem(known, 1))}
      named = folder_named_like(media_item, libraries) -> named
      match?([_], libraries) -> {hd(libraries).id, ""}
      true -> nil
    end
  end

  # A title with no files yet: the library-root folder whose name best
  # matches it ("The Gilded Age (2022)" for The Gilded Age), if any is close.
  defp folder_named_like(%MediaItem{title: title}, libraries) when is_binary(title) do
    libraries
    |> Enum.flat_map(fn library_path ->
      with {:ok, location} <- Storage.location(library_path),
           {:ok, names} <- Storage.list_subdirs(location, "") do
        Enum.map(names, &{Text.title_similarity(title, strip_year(&1)), library_path.id, &1})
      else
        _error -> []
      end
    end)
    |> Enum.filter(fn {score, _id, _name} -> score >= @folder_match_floor end)
    |> Enum.max_by(fn {score, _id, _name} -> score end, fn -> nil end)
    |> case do
      {_score, lp_id, name} -> {lp_id, name}
      nil -> nil
    end
  end

  defp folder_named_like(_item, _libraries), do: nil

  defp strip_year(name), do: String.replace(name, ~r/[\s._-]*[\(\[]?\d{4}[\)\]]?\s*$/, "")

  @doc "Lists one folder. A folder that cannot be read comes back with `error` set."
  @spec list(LibraryPath.t(), String.t(), MediaItem.t() | Episode.t()) :: Listing.t()
  def list(%LibraryPath{} = library_path, dir, target) do
    listing = %Listing{library_path: library_path, dir: dir}

    with {:ok, location} <- Storage.location(library_path),
         {:ok, folders} <- Storage.list_subdirs(location, dir),
         {:ok, entries} <- Storage.list_dir(Location.local(Path.join(library_path.path, dir))) do
      extensions = Scanner.extensions_for_library_type(library_path.type)

      videos =
        Enum.filter(entries, &(String.downcase(Path.extname(&1.relative_path)) in extensions))

      %Listing{
        listing
        | folders: folders |> Enum.reject(&hidden?/1) |> sort_names(),
          files: annotate(library_path, dir, videos, target)
      }
    else
      {:error, error} -> %Listing{listing | error: error}
    end
  end

  @doc "The relative dir of a child folder, or `:error` when it is not in the listing."
  @spec child(Listing.t(), String.t()) :: {:ok, String.t()} | :error
  def child(%Listing{folders: folders, dir: dir}, name) do
    if name in folders, do: {:ok, join(dir, name)}, else: :error
  end

  @doc "The parent of a relative dir; `nil` when already at the library root."
  @spec parent(String.t()) :: String.t() | nil
  def parent(""), do: nil

  def parent(dir) do
    case Path.dirname(dir) do
      "." -> ""
      up -> up
    end
  end

  defp annotate(library_path, dir, videos, target) do
    paths = Enum.map(videos, &join(dir, &1.relative_path))
    owned = owned_paths(library_path.id, paths)
    candidates = candidates_by_path(library_path.id, paths)
    type = media_type(target)

    videos
    |> Enum.map(fn entry ->
      rel = join(dir, entry.relative_path)
      candidate = Map.get(candidates, rel)

      {status, candidate_id} =
        cond do
          MapSet.member?(owned, rel) -> {:owned, nil}
          is_nil(candidate) -> {:unscanned, nil}
          attachable?(candidate, type) -> {:attachable, candidate.id}
          true -> {:busy, nil}
        end

      %Entry{
        name: entry.relative_path,
        relative_path: rel,
        size: entry.size,
        status: status,
        candidate_id: candidate_id
      }
    end)
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  defp attachable?(%ImportCandidate{queued_op: nil, media_type: mt}, type),
    do: is_nil(mt) or mt == type

  defp attachable?(_candidate, _type), do: false

  defp owned_paths(_lp_id, []), do: MapSet.new()

  defp owned_paths(lp_id, paths) do
    from(f in MediaFile,
      where: f.library_path_id == ^lp_id and f.relative_path in ^paths,
      select: f.relative_path
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp candidates_by_path(_lp_id, []), do: %{}

  defp candidates_by_path(lp_id, paths) do
    from(c in ImportCandidate, where: c.library_path_id == ^lp_id and c.relative_path in ^paths)
    |> Repo.all()
    |> Map.new(&{&1.relative_path, &1})
  end

  defp item_files(%MediaItem{} = item) do
    own = loaded(item.media_files)
    episode_files = item.episodes |> loaded() |> Enum.flat_map(&loaded(&1.media_files))
    own ++ episode_files
  end

  defp loaded(list) when is_list(list), do: list
  defp loaded(_not_loaded), do: []

  # The folder holding the file, stepping out of a "Season 04" style folder
  # so a show opens on its own folder rather than one season.
  defp title_dir(relative_path) do
    dir = parent(relative_path) || ""

    if dir != "" and Regex.match?(@season_dir, Path.basename(dir)),
      do: parent(dir),
      else: dir
  end

  defp join("", name), do: name
  defp join(dir, name), do: Path.join(dir, name)

  defp hidden?(name), do: String.starts_with?(name, ".")

  defp sort_names(names), do: Enum.sort_by(names, &String.downcase/1)

  defp media_type(%Episode{}), do: "tv_show"
  defp media_type(%MediaItem{type: type}), do: type
end
