defmodule MydiaWeb.MediaLive.Show.Loaders do
  @moduledoc """
  Data loading functions for the MediaLive.Show page.
  Handles loading media items, downloads, timeline events, and related data.
  """

  import Ecto.Query, warn: false

  alias Mydia.Media
  alias Mydia.Downloads
  alias Mydia.Events
  alias Mydia.Events.Presentation
  alias Mydia.Library.MediaFile
  alias MydiaWeb.ActivityLive.EventText
  alias MydiaWeb.MediaLive.Show.DownloadSummary

  def load_media_item(scope, id) do
    preload_list = build_preload_list()
    Media.get_media_item!(scope, id, preload: preload_list)
  end

  defp build_preload_list do
    # Untrashed media files, extras included: the movie page needs to see
    # extras in order to display them, split out from versions in the
    # component. Use MediaFile.versions/0 instead wherever the caller needs
    # to pick *the* file for a media item (playback, upgrades).
    active_files_query = MediaFile.active() |> preload(:library_path)

    [
      quality_profile: [],
      episodes: [media_files: active_files_query, downloads: :media_item],
      media_files: active_files_query,
      downloads: []
    ]
  end

  @doc """
  Assigns `downloads` and the `DownloadSummary` derived from them. Call it
  after `:media_item` is assigned: the summary reads its episodes.
  """
  def assign_downloads(socket, downloads) do
    episodes = socket.assigns.media_item.episodes

    socket
    |> Phoenix.Component.assign(:downloads_with_status, downloads)
    |> Phoenix.Component.assign(:download_summary, DownloadSummary.build(downloads, episodes))
  end

  def load_downloads_with_status(media_item) do
    # Get all downloads with real-time status from clients
    all_downloads = Downloads.list_downloads_with_status(filter: :all, bounded: true)

    # Filter to only downloads for this media item
    all_downloads
    |> Enum.filter(fn download_map ->
      download_map.media_item_id == media_item.id or
        (download_map.episode_id &&
           Enum.any?(media_item.episodes || [], fn ep -> ep.id == download_map.episode_id end))
    end)
  end

  def load_timeline_events(media_item, user) do
    # Scoped by viewer: playback events record resource_type "media_item", so an
    # unscoped read would show a guest every account's watch activity here.
    events = Events.get_visible_resource_events(user, "media_item", media_item.id, limit: 50)

    # Format each event for timeline display
    events
    |> Enum.reject(&metadata_enriched_event?/1)
    |> Enum.map(fn event ->
      formatted = Events.format_for_timeline(event)

      # Merge formatted properties with event data needed by template
      Map.merge(formatted, %{
        title: EventText.title(event),
        description: Presentation.detail(event) || EventText.no_detail(),
        timestamp: event.inserted_at,
        metadata: MydiaWeb.MediaLive.Show.Formatters.format_metadata_for_display(event)
      })
    end)
  end

  defp metadata_enriched_event?(%{type: "media_item.updated", metadata: %{"reason" => reason}}) do
    String.contains?(reason, "Metadata enriched")
  end

  defp metadata_enriched_event?(_event), do: false

  # Load next episode to watch for TV shows
  def load_next_episode(media_item, socket) do
    if media_item.type == "tv_show" do
      user_id = socket.assigns.current_user.id

      case Mydia.Playback.get_next_episode(media_item.id, user_id) do
        {:continue, episode} -> {episode, :continue}
        {:next, episode} -> {episode, :next}
        {:start, episode} -> {episode, :start}
        :all_watched -> {nil, :all_watched}
        nil -> {nil, nil}
      end
    else
      {nil, nil}
    end
  end

  @doc """
  Assigns the resolved target library, the reason, and the candidate list.
  """
  def assign_target_library(socket, media_item) do
    {library, reason} =
      case Mydia.Library.TargetResolver.resolve(media_item) do
        {:ok, library, reason} -> {library, reason}
        {:error, :no_compatible_library} -> {nil, nil}
      end

    media_type = if media_item.type == "movie", do: :movie, else: :tv_show

    socket
    |> Phoenix.Component.assign(:target_library, library)
    |> Phoenix.Component.assign(:target_reason, reason)
    |> Phoenix.Component.assign(
      :target_library_candidates,
      MydiaWeb.Live.Helpers.MediaAddHelpers.candidate_libraries(media_type)
    )
  end
end
