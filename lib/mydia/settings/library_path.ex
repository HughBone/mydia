defmodule Mydia.Settings.LibraryPath do
  @moduledoc """
  Schema for library paths that should be monitored for media files.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Mydia.Media.MediaCategory

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{
          id: binary() | nil,
          path: String.t() | nil,
          name: String.t() | nil,
          type: atom() | nil,
          monitored: boolean(),
          scan_interval: integer() | nil,
          last_scan_at: DateTime.t() | nil,
          last_scan_status: atom() | nil,
          last_scan_error: String.t() | nil,
          from_env: boolean(),
          disabled: boolean(),
          category_paths: map(),
          auto_organize: boolean(),
          auto_import: boolean(),
          write_nfo: boolean(),
          auto_rename: boolean(),
          tv_metadata_source: atom() | nil,
          default_for_movies: boolean(),
          default_for_series: boolean(),
          default_for_anime: boolean(),
          indexer_selection: %{optional(String.t()) => [String.t()]},
          indexer_scope: String.t() | nil,
          indexer_names: [String.t()],
          quality_profile:
            Mydia.Settings.QualityProfile.t() | nil | Ecto.Association.NotLoaded.t(),
          quality_profile_id: binary() | nil,
          updated_by: Mydia.Accounts.User.t() | nil | Ecto.Association.NotLoaded.t(),
          updated_by_id: binary() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  @path_types [:movies, :series, :anime]
  @movie_library_types [:movies]
  # Anime is a TV library of its own: both hold series, and anime shows are
  # routed to the anime library by their category.
  @series_library_types [:series, :anime]
  @anime_library_types [:anime]
  @scan_statuses [:success, :failed, :in_progress]
  @tv_metadata_sources [:tvdb, :tmdb]

  @doc "Library types that can serve as the default target for each media kind."
  def movie_library_types, do: @movie_library_types
  def series_library_types, do: @series_library_types
  def anime_library_types, do: @anime_library_types

  @doc "All library types."
  def path_types, do: @path_types

  @doc "Valid TV metadata source providers for series/anime libraries."
  def tv_metadata_sources, do: @tv_metadata_sources

  schema "library_paths" do
    field :path, :string
    # Optional label shown in the UI instead of the folder name.
    field :name, :string
    field :type, Ecto.Enum, values: @path_types
    field :monitored, :boolean, default: true
    field :scan_interval, :integer
    field :last_scan_at, :utc_datetime
    field :last_scan_status, Ecto.Enum, values: @scan_statuses
    field :last_scan_error, :string
    # Tracks if this library path was created from environment variables
    field :from_env, :boolean, default: false
    # Controls whether the library path is hidden from the UI
    field :disabled, :boolean, default: false
    # Map of category -> relative path for auto-organization
    field :category_paths, :map, default: %{}
    # Enable/disable auto-organization for this library
    field :auto_organize, :boolean, default: false
    # Enable/disable automatic record creation from discovered files
    field :auto_import, :boolean, default: false
    # Enable/disable writing Jellyfin-compatible NFO metadata files alongside media files
    field :write_nfo, :boolean, default: false
    # Enable/disable automatic file renaming on import (TRaSH Guides format)
    field :auto_rename, :boolean, default: true
    # Metadata provider for TV shows in this library (series/anime only)
    field :tv_metadata_source, Ecto.Enum, values: @tv_metadata_sources, default: :tvdb
    # At most one library per media kind may be the default download target.
    field :default_for_movies, :boolean, default: false
    field :default_for_series, :boolean, default: false
    field :default_for_anime, :boolean, default: false
    # Which indexers searches for this library's media use, see
    # `normalize_indexer_selection/1`. Empty means every enabled indexer.
    field :indexer_selection, :map, default: %{}
    # Indexer names (env LIBRARY_PATH_<N>_INDEXERS): Prowlarr or Jackett
    # indexer names, or a Mydia indexer's name for all of it. When set, the
    # library searches only those. See Mydia.Indexers.IndexerNames.
    field :indexer_names, Mydia.Settings.StringListType, default: []
    # Form-only switch between "all" indexers and the "selected" ones above.
    field :indexer_scope, :string, virtual: true

    belongs_to :quality_profile, Mydia.Settings.QualityProfile
    belongs_to :updated_by, Mydia.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for creating or updating a library path.
  """
  def changeset(library_path, attrs) do
    library_path
    |> cast(attrs, [
      :path,
      :name,
      :type,
      :monitored,
      :scan_interval,
      :last_scan_at,
      :last_scan_status,
      :last_scan_error,
      :quality_profile_id,
      :updated_by_id,
      :from_env,
      :disabled,
      :category_paths,
      :auto_organize,
      :auto_import,
      :write_nfo,
      :auto_rename,
      :tv_metadata_source,
      :default_for_movies,
      :default_for_series,
      :default_for_anime,
      :indexer_names
    ])
    |> normalize_indexer_names()
    |> cast_indexer_selection(attrs)
    |> validate_required([:path, :type])
    |> normalize_name()
    |> validate_length(:name, max: 60)
    |> validate_inclusion(:type, @path_types)
    |> validate_inclusion(:tv_metadata_source, @tv_metadata_sources)
    |> validate_number(:scan_interval, greater_than_or_equal_to: 900)
    |> validate_category_paths()
    |> validate_default_flag_types()
    |> unique_constraint(:default_for_movies,
      name: :library_paths_single_default_for_movies,
      message: "another library is already the default for movies"
    )
    |> unique_constraint(:default_for_series,
      name: :library_paths_single_default_for_series,
      message: "another library is already the default for series"
    )
    |> unique_constraint(:default_for_anime,
      name: :library_paths_single_default_for_anime,
      message: "another library is already the default for anime"
    )
    |> unique_constraint(:path)
  end

  @doc """
  The label the UI shows for a library: its name, else its folder name.
  Accepts runtime structs and plain maps as well as rows.
  """
  @spec display_name(%{
          required(:path) => String.t(),
          optional(:name) => String.t() | nil,
          optional(atom()) => term()
        }) :: String.t()
  def display_name(%{path: path} = library_path) do
    case Map.get(library_path, :name) do
      name when is_binary(name) and name != "" -> name
      _ -> fallback_name(path)
    end
  end

  @doc """
  Labels for a list of libraries shown side by side, keyed by id.

  Each label is `display_name/1`; when two or more libraries in the list share
  a label (for example `/disk1/Movies` and `/disk2/Movies`), those get the path
  appended so they can be told apart.
  """
  @spec display_names([%{required(:id) => term(), required(:path) => String.t()}]) :: %{
          term() => String.t()
        }
  def display_names(library_paths) do
    labels = Map.new(library_paths, &{&1.id, display_name(&1)})
    counts = labels |> Map.values() |> Enum.frequencies()

    Map.new(library_paths, fn lp ->
      label = Map.fetch!(labels, lp.id)

      if Map.fetch!(counts, label) > 1,
        do: {lp.id, "#{label} (#{lp.path})"},
        else: {lp.id, label}
    end)
  end

  defp fallback_name(path) do
    case path |> String.trim_trailing("/") |> Path.basename() do
      "" -> path
      basename -> basename
    end
  end

  defp normalize_name(changeset) do
    case get_change(changeset, :name) do
      name when is_binary(name) ->
        case String.trim(name) do
          "" -> put_change(changeset, :name, nil)
          trimmed -> put_change(changeset, :name, trimmed)
        end

      _ ->
        changeset
    end
  end

  @doc """
  Normalizes an indexer selection into its stored shape.

  The stored shape is `%{indexer => prowlarr_indexer_ids}`, keyed by indexer
  config id (the admin UI) or indexer name (env, YAML and Nix config), where the
  list holds Prowlarr's own integer indexer ids as strings. An empty list means
  everything that indexer config searches (all of a Prowlarr's indexers, or a
  Jackett/Newznab feed as a whole). A config missing from a non-empty map is not
  searched for the library; an empty map means every enabled indexer.

  Accepts the form's raw shape too, where a config's list may hold `"*"` (the
  whole config) and blank strings from hidden inputs.
  """
  @spec normalize_indexer_selection(term()) :: %{optional(String.t()) => [String.t()]}
  def normalize_indexer_selection(selection) when is_map(selection) do
    for {config_id, ids} <- selection,
        config_id = to_string(config_id),
        config_id not in ["", "_"],
        ids = ids |> List.wrap() |> Enum.map(&to_string/1) |> Enum.reject(&(&1 == "")),
        ids != [],
        into: %{} do
      if "*" in ids, do: {config_id, []}, else: {config_id, ids |> Enum.uniq() |> Enum.sort()}
    end
  end

  def normalize_indexer_selection(_selection), do: %{}

  # The form sends `indexer_scope` ("all" or "selected") with the checked
  # indexers; other callers may pass `indexer_selection` directly.
  defp cast_indexer_selection(changeset, attrs) do
    scope = attr(attrs, :indexer_scope)
    raw = attr(attrs, :indexer_selection)

    case scope do
      "all" ->
        changeset
        |> put_change(:indexer_scope, "all")
        |> put_change(:indexer_selection, %{})

      "selected" ->
        selection = normalize_indexer_selection(raw)

        changeset
        |> put_change(:indexer_scope, "selected")
        |> put_change(:indexer_selection, selection)
        |> require_an_indexer(selection)

      _ when is_nil(raw) ->
        changeset

      _ ->
        put_change(changeset, :indexer_selection, normalize_indexer_selection(raw))
    end
  end

  # Names match case-insensitively, so duplicates differing in case collapse.
  defp normalize_indexer_names(changeset) do
    case get_change(changeset, :indexer_names) do
      names when is_list(names) ->
        normalized =
          names
          |> Enum.map(&String.trim/1)
          |> Enum.reject(&(&1 == ""))
          |> Enum.uniq_by(&String.downcase/1)

        put_change(changeset, :indexer_names, normalized)

      _ ->
        changeset
    end
  end

  defp require_an_indexer(changeset, selection) when selection == %{},
    do: add_error(changeset, :indexer_selection, "select at least one indexer")

  defp require_an_indexer(changeset, _selection), do: changeset

  defp attr(attrs, key) when is_map(attrs),
    do: Map.get(attrs, key, Map.get(attrs, Atom.to_string(key)))

  @doc """
  Validates that category_paths keys are valid MediaCategory values.
  """
  def validate_category_paths(changeset) do
    case get_change(changeset, :category_paths) do
      nil ->
        changeset

      category_paths when is_map(category_paths) ->
        invalid_keys =
          category_paths
          |> Map.keys()
          |> Enum.reject(&valid_category_key?/1)

        if invalid_keys == [] do
          changeset
        else
          add_error(
            changeset,
            :category_paths,
            "contains invalid category keys: #{Enum.join(invalid_keys, ", ")}"
          )
        end

      _ ->
        add_error(changeset, :category_paths, "must be a map")
    end
  end

  defp valid_category_key?(key) when is_binary(key) do
    # Use MediaCategory.all() to check if the string matches a valid category
    # This avoids issues with String.to_existing_atom when the atom isn't loaded yet
    valid_keys = MediaCategory.all() |> Enum.map(&Atom.to_string/1)
    key in valid_keys
  end

  defp valid_category_key?(key) when is_atom(key), do: MediaCategory.valid?(key)
  defp valid_category_key?(_), do: false

  @doc """
  Rejects a default flag the library's own `type` cannot serve.

  A :movies library cannot be the series default, and vice versa. Only an
  :anime library can be the anime default, and only a :series library the
  series default.
  """
  def validate_default_flag_types(changeset) do
    type = get_field(changeset, :type)

    changeset
    |> validate_flag_for_type(:default_for_movies, type, @movie_library_types, "movies")
    |> validate_flag_for_type(:default_for_series, type, [:series], "series")
    |> validate_flag_for_type(:default_for_anime, type, @anime_library_types, "anime")
  end

  defp validate_flag_for_type(changeset, field, type, allowed_types, kind_label) do
    if get_field(changeset, field) && type not in allowed_types do
      add_error(
        changeset,
        field,
        "cannot be the default #{kind_label} library for a #{type} library"
      )
    else
      changeset
    end
  end

  @doc """
  Resolves the full destination path for a media item based on its category.

  If the library has auto_organize enabled and a category path is configured
  for the given category, returns: library_path / category_path / media_folder

  Otherwise returns: library_path / media_folder

  ## Examples

      iex> library = %LibraryPath{path: "/media/movies", category_paths: %{"anime_movie" => "Anime"}, auto_organize: true}
      iex> resolve_category_path(library, :anime_movie, "Spirited Away (2001)")
      "/media/movies/Anime/Spirited Away (2001)"

      iex> library = %LibraryPath{path: "/media/movies", category_paths: %{}, auto_organize: false}
      iex> resolve_category_path(library, :movie, "The Matrix (1999)")
      "/media/movies/The Matrix (1999)"
  """
  @spec resolve_category_path(%__MODULE__{}, atom() | String.t(), String.t()) :: String.t()
  def resolve_category_path(%__MODULE__{} = library_path, category, media_folder) do
    category_key = if is_atom(category), do: Atom.to_string(category), else: category

    category_subpath =
      if library_path.auto_organize do
        Map.get(library_path.category_paths || %{}, category_key)
      end

    case category_subpath do
      nil -> Path.join(library_path.path, media_folder)
      subpath -> Path.join([library_path.path, subpath, media_folder])
    end
  end
end
