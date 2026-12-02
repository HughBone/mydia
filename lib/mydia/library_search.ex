defmodule Mydia.LibrarySearch do
  @moduledoc """
  Library search: finding media the user already has.

  Not to be confused with `Mydia.Search`, which is *indexer* search backoff —
  querying torrent and usenet indexers for downloadable releases. The two share
  no code and must not be conflated.

  Search sits on top of `Mydia.Media` but returns its own grouped result shape,
  so it lives in its own context.

      {:ok, results} = Mydia.LibrarySearch.search(user, "alien", limit: 20)

  ## Options

    * `:types` - sections to include, any of `:movie`, `:tv_show` and
      `:episode`. Defaults to all three.
    * `:limit` - rows per section. Defaults to 20.

  ## Query shape

  Each requested section runs one row query and one `COUNT` query, so a full
  search is six queries plus one `Scope.for_user/1` lookup resolved once for
  the whole request (skipped for admins). Movies and TV shows share
  the `media_items` table but still get their own query pair: splitting a
  single result set in Elixir would break the per-section limit, since one
  `LIMIT 20` over both types cannot guarantee twenty of each.

  The counts are deliberate. Section headers show a total and each section offers
  "Show all", both of which need a real count rather than the length of an
  already-truncated page.

  ## Matching

  Each normalized token contributes one `LIKE %token%` predicate and all of them
  are `AND`-ed, which makes matching word-order independent: "night journey"
  matches "Long Day's Journey Into Night". Media items match on `title` or
  `original_title`; episodes on `episodes.title`.

  ## Indexes

  No index work is required and none is planned. `media_items.title` is already
  indexed, `episodes.title` is not, and a leading-wildcard
  `LIKE` cannot use a B-tree index either way. At this scale — thousands of media
  items, tens of thousands of episodes — a scan completes in well under a
  millisecond. Recorded so the omission reads as deliberate.

  ## Authorization

  `user` is a required positional argument, never an option, because this is the
  one place the feature can leak data and a positional argument is compiler
  enforced. `Scope.for_user/1` is resolved once, up front, and threaded into
  every section: movies, shows, and episodes are filtered with `Mydia.Media.Restrictions`, the same predicate the rest of
  `Mydia.Media` uses. A restricted account gets no more from search than it
  gets from browsing.
  """

  import Ecto.Query, warn: false
  require Mydia.LibrarySearch.Rank

  alias Mydia.Accounts.Scope
  alias Mydia.Accounts.User
  alias Mydia.LibrarySearch.{Rank, Result, Results, Section, Tokenizer}
  alias Mydia.Media.{Episode, MediaItem}
  alias Mydia.Media.Posters
  alias Mydia.Media.Restrictions
  alias Mydia.Metadata.Access, as: MetadataAccess
  alias Mydia.Repo

  @default_limit 20
  @section_order [:movie, :tv_show, :episode]

  @doc """
  Searches the user's library and returns grouped sections.

  Returns `{:ok, %Results{}}`. A query that normalizes to zero tokens returns
  empty sections without touching the database. Sections with no matches are
  omitted from the response entirely.
  """
  @spec search(User.t(), String.t(), keyword()) :: {:ok, Results.t()}
  def search(%User{} = user, query, opts \\ []) do
    types = Keyword.get(opts, :types, @section_order)
    limit = Keyword.get(opts, :limit, @default_limit)
    # Resolved once per search rather than per row/section: an admin
    # short-circuits to unrestricted with no query, and a restricted user's
    # one extra lookup is shared across the whole request.
    scope = Scope.for_user(user)

    case Tokenizer.normalize(query) do
      :empty ->
        {:ok, %Results{sections: [], total_count: 0}}

      {:ok, normalized} ->
        sections =
          @section_order
          |> Enum.filter(&(&1 in types))
          |> Enum.map(&build_section(&1, scope, normalized, limit))
          |> Enum.reject(&(&1.total_count == 0))

        {:ok,
         %Results{
           sections: sections,
           total_count: sections |> Enum.map(& &1.total_count) |> Enum.sum()
         }}
    end
  end

  ## Sections

  defp build_section(type, %Scope{} = scope, normalized, limit) when type in [:movie, :tv_show] do
    base = media_item_base(Atom.to_string(type), normalized, scope)

    results =
      base
      |> media_item_rows(normalized, limit)
      |> Repo.all()
      |> Enum.map(&build_media_item_result(&1, type))

    %Section{type: type, results: results, total_count: Repo.aggregate(base, :count)}
  end

  defp build_section(:episode, %Scope{} = scope, normalized, limit) do
    base = episode_base(normalized, scope)

    results =
      base
      |> episode_rows(normalized, limit)
      |> Repo.all()
      |> Enum.map(&build_episode_result/1)

    %Section{type: :episode, results: results, total_count: Repo.aggregate(base, :count)}
  end

  ## media_items

  defp media_item_base(db_type, normalized, scope) do
    base =
      MediaItem
      |> Restrictions.apply(scope)
      |> where([m], m.type == ^db_type)

    Enum.reduce(normalized.tokens, base, fn token, query ->
      pattern = Tokenizer.contains_pattern(token)

      where(
        query,
        [m],
        fragment("lower(?) LIKE ? ESCAPE '\\'", m.title, ^pattern) or
          fragment("lower(?) LIKE ? ESCAPE '\\'", m.original_title, ^pattern)
      )
    end)
  end

  defp media_item_rows(base, normalized, limit) do
    prefix = Tokenizer.prefix_pattern(normalized.query)
    word = Tokenizer.word_pattern(normalized.query)

    from(m in base,
      select: %{
        item: m,
        rank: selected_as(Rank.rank(m.title, ^normalized.query, ^prefix, ^word), :rank)
      },
      order_by: [desc: selected_as(:rank), asc: m.title],
      limit: ^limit
    )
  end

  defp build_media_item_result(%{item: item, rank: rank}, type) do
    %Result{
      id: item.id,
      type: type,
      title: item.title,
      year: item.year,
      score: rank / 1,
      poster_path: Posters.effective_path(item),
      backdrop_path: MetadataAccess.get_field(item, :backdrop_path),
      tmdb_id: item.tmdb_id,
      tvdb_id: item.tvdb_id,
      imdb_id: item.imdb_id
    }
  end

  ## episodes

  # Restriction is applied to a bare `Episode` first — the same shape as every
  # other `Restrictions.apply_to_episodes/2` call site in `Mydia.Media` — then
  # the `:show` join this module needs for display (title/poster/backdrop) is
  # added on top, referencing only the stable position-0 `e` binding. For an
  # unrestricted scope `apply_to_episodes/2` is a no-op (no join added), so
  # this costs nothing extra in the common case; a restricted scope ends up
  # with two joins to `media_items` (one for the filter, one for display),
  # which is harmless but not free — acceptable here since restricted scopes
  # are the exception, not the rule.
  defp episode_base(normalized, scope) do
    base =
      Episode
      |> Restrictions.apply_to_episodes(scope)
      |> then(&from(e in &1, join: m in assoc(e, :media_item), as: :show))

    Enum.reduce(normalized.tokens, base, fn token, query ->
      pattern = Tokenizer.contains_pattern(token)

      where(query, [e], fragment("lower(?) LIKE ? ESCAPE '\\'", e.title, ^pattern))
    end)
  end

  defp episode_rows(base, normalized, limit) do
    prefix = Tokenizer.prefix_pattern(normalized.query)
    word = Tokenizer.word_pattern(normalized.query)

    from([e, show: m] in base,
      select: %{
        episode: e,
        show: m,
        rank: selected_as(Rank.rank(e.title, ^normalized.query, ^prefix, ^word), :rank)
      },
      order_by: [desc: selected_as(:rank), asc: e.title],
      limit: ^limit
    )
  end

  defp build_episode_result(%{episode: episode, show: show, rank: rank}) do
    %Result{
      id: episode.id,
      type: :episode,
      title: episode.title,
      score: rank / 1,
      subtitle: show.title,
      season_number: episode.season_number,
      episode_number: episode.episode_number,
      parent_id: show.id,
      still_path: MetadataAccess.get_field(episode, :still_path),
      poster_path: Posters.effective_path(show),
      backdrop_path: MetadataAccess.get_field(show, :backdrop_path)
    }
  end
end
