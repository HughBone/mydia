defmodule Mydia.Storage do
  @moduledoc """
  Library storage: local directories.

  Read code takes a `Mydia.Storage.Source` and asks this module for bytes, a
  stat, or an `input/1` to hand ffmpeg. See `lib/mydia/storage/README.md`.
  """

  alias Mydia.Library.MediaFile
  alias Mydia.Settings.LibraryPath
  alias Mydia.Storage.{Entry, Error, Location, Source}

  @spec list(Location.t()) :: {:ok, [Entry.t()]} | {:error, Error.t()}
  def list(%Location{} = loc), do: impl(loc).list(loc)

  @doc """
  The files directly inside the location, with size and mtime. Subdirectories
  are neither listed nor descended into.
  """
  @spec list_dir(Location.t()) :: {:ok, [Entry.t()]} | {:error, Error.t()}
  def list_dir(%Location{} = loc), do: impl(loc).list_dir(loc)

  @doc "Names of the directories directly inside `rel_dir` of the location."
  @spec list_subdirs(Location.t(), String.t()) :: {:ok, [String.t()]} | {:error, Error.t()}
  def list_subdirs(%Location{} = loc, rel_dir), do: Mydia.Storage.Local.list_subdirs(loc, rel_dir)

  @spec validate(Location.t()) :: :ok | {:error, Error.t()}
  def validate(%Location{} = loc), do: impl(loc).validate(loc)

  @spec source(Location.t(), String.t()) :: {:ok, Source.t()}
  def source(%Location{} = loc, relative_path) when is_binary(relative_path),
    do: {:ok, Source.new(loc, relative_path)}

  @spec location(LibraryPath.t()) :: {:ok, Location.t()} | {:error, Error.t()}
  def location(%LibraryPath{path: path}) when is_binary(path), do: {:ok, Location.local(path)}

  def location(_), do: {:error, Error.new(:not_found, "library path is not set")}

  @doc """
  Resolves a stored path (an absolute local path) to a `Source`. This is what
  `MediaFile.storage_path/1`, `Subtitle.file_path` and the trash's recorded
  path hold.
  """
  @spec at(String.t()) :: {:ok, Source.t()} | {:error, Error.t()}
  def at(path) when is_binary(path),
    do: {:ok, Source.new(Location.local(Path.dirname(path)), Path.basename(path))}

  @spec source(MediaFile.t()) :: {:ok, Source.t()} | {:error, Error.t()}
  def source(%MediaFile{relative_path: rel, library_path: %LibraryPath{} = lp})
      when is_binary(rel) do
    with {:ok, loc} <- location(lp), do: source(loc, rel)
  end

  def source(%MediaFile{id: id}),
    do: {:error, Error.new(:not_found, "media file #{id} has no resolvable location")}

  @doc "Source, existence check and `input/1` in one call."
  @spec media_input(MediaFile.t()) :: {:ok, String.t()} | {:error, Error.t()}
  def media_input(%MediaFile{} = mf) do
    with {:ok, source} <- source(mf), do: input(source)
  end

  @spec stat(Source.t()) :: {:ok, Entry.t()} | {:error, Error.t()}
  def stat(%Source{location: loc, relative_path: rel}), do: impl(loc).stat(loc, rel)

  @spec exists?(Source.t()) :: boolean()
  def exists?(%Source{} = source), do: match?({:ok, _}, stat(source))

  @spec input(Source.t()) :: {:ok, String.t()} | {:error, Error.t()}
  def input(%Source{location: loc, relative_path: rel}), do: impl(loc).input(loc, rel)

  @spec read_range(Source.t(), non_neg_integer(), pos_integer()) ::
          {:ok, binary()} | {:error, Error.t()}
  def read_range(%Source{location: loc, relative_path: rel}, offset, length),
    do: impl(loc).read_range(loc, rel, offset, length)

  @spec stream_range(Source.t(), non_neg_integer(), pos_integer(), acc, (binary(), acc ->
                                                                           {:ok, acc}
                                                                           | {:error, term()})) ::
          {:ok, acc} | {:error, Error.t() | term()}
        when acc: term()
  def stream_range(%Source{location: loc, relative_path: rel}, offset, length, acc, fun),
    do: impl(loc).stream_range(loc, rel, offset, length, acc, fun)

  @spec put_file(Source.t(), Path.t(), keyword()) :: :ok | {:error, Error.t()}
  def put_file(%Source{location: loc, relative_path: rel}, local_path, opts \\ []),
    do: impl(loc).put_file(loc, rel, local_path, opts)

  @doc """
  Writes `data`. `exclusive: true` refuses an existing file with kind
  `:exists`; otherwise an existing file is replaced atomically. `mkdir: true`
  creates missing parent directories.
  """
  @spec put_binary(Source.t(), iodata(), keyword()) :: :ok | {:error, Error.t()}
  def put_binary(%Source{location: loc, relative_path: rel}, data, opts \\ []),
    do: impl(loc).put_binary(loc, rel, data, opts)

  @spec copy(Source.t(), Source.t()) :: :ok | {:error, Error.t()}
  def copy(%Source{} = from, %Source{} = to),
    do: impl(from.location).copy(from.location, from.relative_path, to.location, to.relative_path)

  @spec move(Source.t(), Source.t()) :: :ok | {:error, Error.t()}
  def move(%Source{} = from, %Source{} = to),
    do: impl(from.location).move(from.location, from.relative_path, to.location, to.relative_path)

  @doc "Deletes a file. A file that is already gone is `:ok`."
  @spec delete(Source.t()) :: :ok | {:error, Error.t()}
  def delete(%Source{location: loc, relative_path: rel}), do: impl(loc).delete(loc, rel)

  @doc "Deletes everything under `rel_dir` inside `location`. Never the location itself."
  @spec delete_prefix(Location.t(), String.t()) :: :ok | {:error, Error.t()}
  def delete_prefix(%Location{} = loc, rel_dir) do
    segments = rel_dir |> String.trim("/") |> Path.split() |> Enum.reject(&(&1 == ""))

    if segments == [] or Enum.any?(segments, &(&1 in [".", ".."])) do
      {:error, Error.new(:misconfigured, "refusing to delete a whole storage location")}
    else
      impl(loc).delete_prefix(loc, rel_dir)
    end
  end

  @doc """
  Names directly inside the directory at `dir` (a stored path). A listing
  failure is an error, never `{:ok, []}`: callers reconcile against it.
  """
  @spec ls(String.t()) :: {:ok, [String.t()]} | {:error, Error.t()}
  def ls(dir) when is_binary(dir), do: Mydia.Storage.Local.ls(Location.local(dir), "")

  @spec read(Source.t()) :: {:ok, binary()} | {:error, Error.t()}
  def read(%Source{} = source) do
    with {:ok, %Entry{size: size}} <- stat(source) do
      if size == 0, do: {:ok, ""}, else: read_range(source, 0, size)
    end
  end

  @doc "Copies a file to a local path, creating its directory."
  @spec download(Source.t(), Path.t()) :: :ok | {:error, Error.t()}
  def download(%Source{} = source, local_path) do
    with {:ok, %Entry{size: size}} <- stat(source),
         :ok <- local_mkdir(Path.dirname(local_path)),
         {:ok, io} <- local_open(local_path) do
      result =
        try do
          if size == 0,
            do: {:ok, nil},
            else: stream_range(source, 0, size, nil, &write_chunk(io, local_path, &1, &2))
        after
          File.close(io)
        end

      case result do
        {:ok, _} ->
          :ok

        {:error, reason} ->
          File.rm(local_path)
          {:error, as_error(reason, source)}
      end
    end
  end

  @doc "False for a missing file and for any storage error."
  @spec path_exists?(String.t()) :: boolean()
  def path_exists?(path) do
    {:ok, source} = at(path)
    exists?(source)
  end

  @spec read_path(String.t()) :: {:ok, binary()} | {:error, Error.t()}
  def read_path(path), do: with({:ok, source} <- at(path), do: read(source))

  @spec delete_path(String.t()) :: :ok | {:error, Error.t()}
  def delete_path(path), do: with({:ok, source} <- at(path), do: delete(source))

  defp local_mkdir(dir) do
    case File.mkdir_p(dir) do
      :ok -> :ok
      {:error, reason} -> {:error, Error.from_posix(reason, dir)}
    end
  end

  defp local_open(path) do
    case File.open(path, [:write, :binary, :raw]) do
      {:ok, io} -> {:ok, io}
      {:error, reason} -> {:error, Error.from_posix(reason, path)}
    end
  end

  defp write_chunk(io, path, chunk, acc) do
    case :file.write(io, chunk) do
      :ok -> {:ok, acc}
      {:error, reason} -> {:error, Error.from_posix(reason, path)}
    end
  end

  defp as_error(%Error{} = error, _source), do: error

  defp as_error(other, source),
    do: Error.new(:provider, "#{inspect(other)} reading #{source.path}")

  @doc "Strips the query string (presigned credentials) from a URL. Paths pass through."
  @spec redact(String.t() | nil) :: String.t() | nil
  def redact("http" <> _ = url), do: url |> URI.parse() |> Map.put(:query, nil) |> URI.to_string()
  def redact(other), do: other

  @doc """
  Renders a term for logging with every URL query string removed. Tool output
  (ffmpeg stderr, error tuples) can echo the presigned input URL.
  """
  @spec redact_text(term()) :: String.t()
  def redact_text(text) when is_binary(text),
    do: Regex.replace(~r/(https?:\/\/[^\s'"?]+)\?[^\s'"]*/, text, "\\1")

  def redact_text(term), do: term |> inspect() |> redact_text()

  defp impl(%Location{kind: :local}), do: Mydia.Storage.Local
end
