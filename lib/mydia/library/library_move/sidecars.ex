defmodule Mydia.Library.LibraryMove.Sidecars do
  @moduledoc """
  The subtitle, NFO and EDL files that sit beside a video and travel with it:
  `glass.en.srt`, `glass.nfo` and `glass.edl` next to `glass.mkv`. Left
  behind, they would no longer match the video.
  """

  alias Mydia.Library
  alias Mydia.Library.FileRanking
  alias Mydia.Library.MediaFile

  @extensions ~w(.srt .ass .ssa .vtt .nfo .edl)

  @doc """
  Absolute paths of the sidecars that belong to `media_file` where it sits
  (or sat: an unsaved struct for an old location works too), with
  `:library_path` loaded. A name that starts with the video's also has to be
  owned by it under `owned_by/2`, so `Glass.mkv`
  never takes `Glass.Harbor.en.srt` from `Glass.Harbor.mkv` beside it.
  Compute this before the row moves: afterwards the file is no longer among
  the folder's siblings. A folder that does not exist has none; any other
  listing failure is an error, so a move retries instead of leaving the
  sidecars behind.
  """
  @spec for(MediaFile.t()) :: {:ok, [String.t()]} | {:error, Mydia.Storage.Error.t()}
  def for(%MediaFile{} = media_file) do
    case MediaFile.storage_path(media_file) do
      nil -> {:ok, []}
      video -> list(media_file, video)
    end
  end

  defp list(media_file, video) do
    dir = Path.dirname(video)
    name = Path.basename(video)
    prefix = Path.rootname(name) <> "."

    case Mydia.Storage.ls(dir) do
      {:ok, entries} ->
        candidates = Enum.filter(entries, &sidecar?(&1, name, prefix))

        {:ok,
         media_file
         |> owned_by(candidates)
         |> Enum.map(&Path.join(dir, &1))}

      {:error, %Mydia.Storage.Error{kind: :not_found}} ->
        {:ok, []}

      {:error, _} = error ->
        error
    end
  end

  defp sidecar?(entry, name, prefix) do
    entry != name and String.starts_with?(entry, prefix) and
      String.downcase(Path.extname(entry)) in @extensions
  end

  @doc """
  Where `sidecar` goes when `source_video` moves to `dest_video`: the video's
  name prefix is swapped for the destination's, so `glass.en.srt` beside
  `glass.mkv` becomes `Glass Harbor (2019).en.srt` beside
  `Glass Harbor (2019).mkv`.
  """
  @spec dest_for(String.t(), String.t(), String.t()) :: String.t()
  def dest_for(sidecar, source_video, dest_video) do
    old_root = Path.rootname(Path.basename(source_video))
    new_root = Path.rootname(Path.basename(dest_video))
    tail = String.replace_prefix(Path.basename(sidecar), old_root, "")
    Path.join(Path.dirname(dest_video), new_root <> tail)
  end

  @doc """
  The entries of `filenames` that `media_file` owns where it sits. A file
  belongs to whichever media file in the same folder has the longest
  basename it starts with (ties broken by `Mydia.Library.FileRanking.best/1`),
  so `Movie.Extended.en.srt` belongs to `Movie.Extended.mkv`, not
  `Movie.mkv`. `media_file` counts among the siblings even when its row has
  since moved away, so a move can pass the old location.
  """
  @spec owned_by(MediaFile.t(), [String.t()]) :: [String.t()]
  def owned_by(media_file, filenames) do
    case dir_for(media_file) do
      nil ->
        []

      dir ->
        others =
          media_file.library_path_id
          |> siblings_in_dir(dir)
          |> Enum.reject(&(&1.id == media_file.id))

        Enum.filter(filenames, fn filename ->
          match?(
            %{id: id} when id == media_file.id,
            owning_media_file(filename, [media_file | others])
          )
        end)
    end
  end

  defp dir_for(media_file) do
    case MediaFile.storage_path(media_file) do
      nil -> nil
      path -> Path.dirname(path)
    end
  end

  defp basename_for(path), do: path |> Path.basename() |> Path.rootname()

  # Trashed rows count: a trashed sibling still owns the sidecars beside it.
  defp siblings_in_dir(library_path_id, dir) do
    [library_path_id: library_path_id, preload: [:library_path], include_trashed: true]
    |> Library.list_media_files()
    |> Enum.filter(&(dir_for(&1) == dir))
  end

  defp owning_media_file(entry, siblings) do
    matches =
      siblings
      |> Enum.map(&{&1, &1 |> MediaFile.storage_path() |> basename_for()})
      |> Enum.filter(fn {_media_file, basename} -> String.starts_with?(entry, basename) end)

    case matches do
      [] ->
        nil

      matches ->
        max_length =
          matches |> Enum.map(fn {_media_file, b} -> String.length(b) end) |> Enum.max()

        matches
        |> Enum.filter(fn {_media_file, b} -> String.length(b) == max_length end)
        |> Enum.map(fn {media_file, _b} -> media_file end)
        |> FileRanking.best()
    end
  end
end
