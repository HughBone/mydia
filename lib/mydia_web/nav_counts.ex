defmodule MydiaWeb.NavCounts do
  @moduledoc """
  Keeps the sidebar's counts live in every open LiveView.

  `MydiaWeb.Live.UserAuth`'s `:load_navigation_data` hook computes the counts
  at mount. Without a signal they then sat stale until the user switched pages.
  This process listens to the domain topics that move them and, once per
  burst, broadcasts `{:nav_counts_changed, counts}` on `topic/0`.

  `counts` holds the global counts (active downloads, import candidates to
  review, pending requests), computed here once rather than in every
  LiveView: counting active downloads polls each download client, and doing
  that from every open tab on every download update would hammer them. The
  library totals are not included because they depend on each viewer's access
  restrictions; each LiveView recounts those itself.

  Relaying through one process, rather than having every LiveView subscribe to
  the domain topics, also keeps the hook from receiving a second copy of
  messages a LiveView already subscribes to for its own reasons ("downloads"
  is one).

  Disabled in the test environment (`enabled: false`): it would query the
  repo from outside the sandbox whenever a test broadcast an event.
  """

  use GenServer

  require Logger

  @topic "nav:counts"
  @debounce_ms 2_000

  @type counts :: %{
          downloads_count: non_neg_integer(),
          import_candidate_group_count: non_neg_integer(),
          pending_requests_count: non_neg_integer()
        }

  @doc "The topic carrying `{:nav_counts_changed, counts}`."
  def topic, do: @topic

  @doc "Subscribes the calling process to `{:nav_counts_changed, counts}`."
  def subscribe, do: Phoenix.PubSub.subscribe(Mydia.PubSub, @topic)

  @doc """
  Options: `:name`, `:debounce_ms`, `:enabled` (overrides the app config) and
  `:counts`, a zero-arity function returning `t:counts/0` (for tests).
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init(opts) do
    if Keyword.get(opts, :enabled, Application.get_env(:mydia, __MODULE__, [])[:enabled] != false) do
      Phoenix.PubSub.subscribe(Mydia.PubSub, "downloads")
      Phoenix.PubSub.subscribe(Mydia.PubSub, Mydia.ImportCandidates.Store.all_paths_topic())
      Mydia.Events.subscribe()
      Mydia.MediaRequests.subscribe()

      {:ok,
       %{
         timer: nil,
         debounce_ms: Keyword.get(opts, :debounce_ms, @debounce_ms),
         counts: Keyword.get(opts, :counts, &global_counts/0)
       }}
    else
      :ignore
    end
  end

  @impl true
  def handle_info(:flush, state) do
    state = %{state | timer: nil}

    case safe_counts(state.counts) do
      {:ok, counts} ->
        Phoenix.PubSub.broadcast(Mydia.PubSub, @topic, {:nav_counts_changed, counts})

      :error ->
        :ok
    end

    {:noreply, state}
  end

  # Activity-feed events outside these categories (playback, search, ...)
  # never move a sidebar count.
  def handle_info({:event_created, %{category: category}}, state)
      when category not in ["media", "downloads"] do
    {:noreply, state}
  end

  # Torrents Mydia does not manage are not in the downloads count.
  def handle_info(:external_scan_updated, state), do: {:noreply, state}

  # Anything else on the subscribed topics may have moved a count. The first
  # message of a burst arms the timer; the rest ride along with it.
  def handle_info(_message, %{timer: nil} = state) do
    {:noreply, %{state | timer: Process.send_after(self(), :flush, state.debounce_ms)}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # A failed count (database busy, a client erroring) skips this refresh
  # rather than crashing the relay; the next change retries it.
  defp safe_counts(fun) do
    {:ok, fun.()}
  rescue
    error ->
      Logger.warning("Sidebar counts refresh failed: #{Exception.message(error)}")
      :error
  end

  @doc false
  @spec global_counts() :: counts()
  def global_counts do
    %{
      # Bounded: a client that does not answer in time is read from the last
      # status it gave instead of holding up every tab's sidebar.
      downloads_count: length(Mydia.Downloads.list_active_downloads(bounded: true)),
      import_candidate_group_count: Mydia.ImportCandidates.count_pending(),
      pending_requests_count: Mydia.MediaRequests.count_pending_requests()
    }
  end
end
