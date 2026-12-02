defmodule Mydia.Library.TargetResolver do
  @moduledoc """
  Decides which library a media item's content belongs in.

  This is the single authority for that question. Import, rematch and the
  detail page all route through `resolve/2` so they cannot disagree.

  Resolution order, first match wins:

    1. `:download_override`  - the download row's own `library_path_id`
    2. `:explicit`           - the media item's `library_path_id`
    3. `:existing_files`     - where this item's non-trashed files already live
    4. `:type_default`       - the operator-set default for the item's kind
    5. `:first_compatible`   - the historical rule: first compatible library by
                               `Settings.list_library_paths/1` ordering

  Step 5 is deliberately the pre-existing behaviour, so an install that never
  configures a default resolves exactly as it did before this module existed.

  ## Candidate validation

  Each step produces a candidate that must pass a check before being accepted;
  a failing candidate falls through rather than aborting, because a library can
  be deleted, disabled or retyped long after an item started pointing at it.

  The check differs by step on purpose. An **explicit** choice requires only
  that the library exists, is not disabled, and is type-compatible. It does not
  require `monitored`: unmonitoring means "stop scanning", usually because a
  drive is offline, and silently rerouting an explicit choice to a different
  disk is how one movie ends up in two places. Inferred steps additionally
  require `monitored`, matching the historical behaviour.
  """

  import Ecto.Query

  alias Mydia.Library.MediaFile
  alias Mydia.Media.MediaItem
  alias Mydia.Repo
  alias Mydia.Settings
  alias Mydia.Settings.LibraryPath

  @type reason ::
          :download_override | :explicit | :existing_files | :type_default | :first_compatible

  @movie_types [:movies]
  # Both TV library types can hold any series; the order is the preference used
  # when inferring a target. Anime (by category) prefers the anime library and
  # falls back to the TV one, and vice versa.
  @series_types [:series, :anime]
  @anime_types [:anime, :series]

  @doc """
  Resolves the target library for `media_item`.

  ## Options

    * `:download` - the `%Mydia.Downloads.Download{}` being imported, if any.
      Its `library_path` association supplies step 1.
    * `:library_paths` - candidate list, defaulting to
      `Settings.list_library_paths/0`. Injectable so tests need no global state.
  """
  @spec resolve(MediaItem.t(), keyword()) ::
          {:ok, LibraryPath.t(), reason()} | {:error, :no_compatible_library}
  def resolve(%MediaItem{} = media_item, opts \\ []) do
    library_paths = Keyword.get_lazy(opts, :library_paths, &Settings.list_library_paths/0)
    kind = kind_for(media_item)
    allowed = allowed_types(kind)

    steps = [
      {:download_override, fn -> download_target(opts[:download]) end, :no_validation},
      {:explicit, fn -> explicit_target(media_item, library_paths) end, :explicit_rules},
      {:existing_files, fn -> files_target(media_item, library_paths) end, :inferred_rules},
      {:type_default, fn -> default_target(kind, library_paths) end, :inferred_rules},
      {:first_compatible, fn -> first_compatible(library_paths, allowed) end, :inferred_rules}
    ]

    Enum.find_value(steps, {:error, :no_compatible_library}, fn {reason, produce, rules} ->
      case produce.() do
        nil -> nil
        candidate -> if acceptable?(candidate, allowed, rules), do: {:ok, candidate, reason}
      end
    end)
  end

  @doc """
  The library types that can hold content of `kind`.
  """
  @spec allowed_types(:movies | :series | :anime) :: [atom()]
  def allowed_types(:movies), do: @movie_types
  def allowed_types(:series), do: @series_types
  def allowed_types(:anime), do: @anime_types

  @doc """
  Maps a media item to the kind of library it belongs in.

  A TV show whose category is `anime_series` belongs in an anime library.
  """
  @spec kind_for(MediaItem.t()) :: :movies | :series | :anime
  def kind_for(%MediaItem{type: "movie"}), do: :movies
  def kind_for(%MediaItem{category: category}), do: kind_for_category(category)

  @doc """
  The TV library kind for a media category (atom or string).
  """
  @spec kind_for_category(atom() | String.t() | nil) :: :series | :anime
  def kind_for_category(category) when category in [:anime_series, "anime_series"], do: :anime
  def kind_for_category(_category), do: :series

  @doc """
  Steers an add-time library choice by the item's category.

  Anime and TV are separate libraries, so a TV show classified as
  `:anime_series` that would land in a `:series` library goes to the anime
  library instead (the anime default, else the first usable anime library),
  and a non-anime show headed for an `:anime` library goes to the TV one.
  When no library of the preferred type exists the choice is kept, and a nil
  choice stays nil so import-time resolution decides.
  """
  @spec route_for_category(String.t() | nil, :movie | :tv_show, atom() | String.t() | nil) ::
          String.t() | nil
  def route_for_category(nil, _media_type, _category), do: nil
  def route_for_category(id, :movie, _category), do: id

  def route_for_category(id, :tv_show, category) do
    kind = kind_for_category(category)
    [preferred | _] = allowed_types(kind)

    with %LibraryPath{type: type} when type in @series_types and type != preferred <-
           safe_get(id),
         %LibraryPath{id: target_id} <- preferred_library(kind) do
      target_id
    else
      _ -> id
    end
  end

  defp safe_get(id) do
    Repo.get(LibraryPath, id)
  rescue
    Ecto.Query.CastError -> nil
  end

  defp preferred_library(kind) do
    [preferred | _] = allowed_types(kind)

    case Settings.default_library_for(kind) do
      %LibraryPath{} = library ->
        library

      nil ->
        Enum.find(Settings.list_library_paths(), fn lp ->
          usable?(lp, [preferred]) and not String.starts_with?(to_string(lp.id), "runtime::")
        end)
    end
  end

  ## Candidate producers

  defp download_target(nil), do: nil
  defp download_target(%{library_path: %LibraryPath{} = library_path}), do: library_path

  # Fall back to the id when the association is not preloaded. Without this a
  # caller passing a Download whose `library_path_id` is set but whose
  # `library_path` was never loaded would silently skip the override and
  # resolve somewhere else.
  defp download_target(%{library_path_id: id}) when not is_nil(id), do: Repo.get(LibraryPath, id)

  defp download_target(_), do: nil

  defp explicit_target(%MediaItem{library_path_id: nil}, _paths), do: nil

  defp explicit_target(%MediaItem{library_path_id: id}, paths) do
    Enum.find(paths, &(to_string(&1.id) == to_string(id))) || Repo.get(LibraryPath, id)
  end

  defp files_target(%MediaItem{id: id}, paths) do
    MediaFile
    |> where([f], f.media_item_id == ^id)
    |> where([f], is_nil(f.trashed_at))
    |> where([f], not is_nil(f.library_path_id))
    |> group_by([f], f.library_path_id)
    # library_path_id is the tertiary key so an exact tie on both count and
    # recency still resolves the same way on every run.
    |> order_by([f], desc: count(f.id), desc: max(f.inserted_at), asc: f.library_path_id)
    |> limit(1)
    |> select([f], f.library_path_id)
    |> Repo.one()
    |> case do
      nil -> nil
      library_path_id -> Enum.find(paths, &(to_string(&1.id) == to_string(library_path_id)))
    end
  end

  # Anime without an anime library of its own goes to the TV default.
  defp default_target(:anime, paths) do
    Settings.default_library_for(:anime) ||
      if Enum.any?(paths, &usable?(&1, [:anime])),
        do: nil,
        else: Settings.default_library_for(:series)
  end

  defp default_target(kind, _paths), do: Settings.default_library_for(kind)

  # `allowed` is ordered by preference: the first type with a usable library wins.
  defp first_compatible(paths, allowed) do
    Enum.find_value(allowed, fn type -> Enum.find(paths, &usable?(&1, [type])) end)
  end

  defp usable?(path, types),
    do: path.type in types and path.monitored and not disabled?(path)

  ## Candidate validation

  # A download-level override is honoured as-is: `download.library_path_id` is
  # an explicit per-download choice already made against one specific path, so
  # the resolver does not second-guess it against the media item's allowed
  # types.
  #
  # Note this skips every check, `disabled?/1` and `monitored` included, not
  # just the type allow-list. The escape hatch originally existed so a music,
  # books, or adult library could receive a download whose type no allow-list
  # would accept; those types are gone and what remains is an operator override
  # that outranks the resolver's own preferences. Narrowing it to reject
  # disabled paths would be a behaviour change, not a cleanup.
  defp acceptable?(%LibraryPath{}, _allowed, :no_validation), do: true

  defp acceptable?(%LibraryPath{} = candidate, allowed, rules) do
    candidate.type in allowed and not disabled?(candidate) and
      (rules == :explicit_rules or candidate.monitored)
  end

  defp acceptable?(_, _, _), do: false

  defp disabled?(%LibraryPath{disabled: true}), do: true
  defp disabled?(_), do: false
end
