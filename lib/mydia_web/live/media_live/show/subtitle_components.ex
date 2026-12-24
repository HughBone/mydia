defmodule MydiaWeb.MediaLive.Show.SubtitleComponents do
  @moduledoc """
  Subtitle track rows for the media detail page.

  Split out of `components.ex` rather than added to it: that file is already
  large, and these rows carry their own form state.
  """
  use MydiaWeb, :html

  @max_visible_codes 3

  @doc """
  The language codes for one media file's subtitle tracks, for a file row.

  Renders nothing when the file has no tracks: a repeated "none" line down a
  170-episode season is noise, and the row's subtitle button stays present
  regardless, so an empty file is still actionable.

  Origin is deliberately not encoded here. Whether a track is embedded, sidecar,
  downloaded, or uploaded is visible in the manage modal, where it is
  actionable.
  """
  attr :tracks, :list, required: true
  attr :id, :string, required: true

  def subtitle_badges(assigns) do
    codes = summarize_codes(assigns.tracks)

    assigns =
      assigns
      |> assign(:visible_codes, Enum.take(codes, @max_visible_codes))
      |> assign(:overflow_count, max(length(codes) - @max_visible_codes, 0))

    ~H"""
    <div
      :if={@visible_codes != []}
      id={"subtitle-badges-#{@id}"}
      class="flex flex-wrap items-center gap-1"
    >
      <.icon name="hero-language" class="w-3.5 h-3.5 opacity-50 shrink-0" />
      <span
        :for={code <- @visible_codes}
        data-subtitle-code={code}
        class="badge badge-xs badge-outline"
      >
        {String.upcase(code)}
      </span>
      <span :if={@overflow_count > 0} class="badge badge-xs badge-ghost">
        +{@overflow_count}
      </span>
    </div>
    """
  end

  # Distinct languages, in first-seen order.
  defp summarize_codes(tracks) do
    tracks
    |> Enum.map(&(&1.language || "und"))
    |> Enum.uniq()
  end

  attr :track, :map, required: true
  attr :media_file_id, :string, required: true

  attr :can_edit, :boolean,
    default: false,
    doc: "Renders the offset and delete controls. The server checks again."

  def subtitle_track_row(assigns) do
    ~H"""
    <div class="flex flex-col gap-2 py-2 border-b border-base-300 last:border-0 sm:flex-row sm:items-center sm:justify-between">
      <div class="flex flex-wrap items-center gap-2 min-w-0">
        <span class="badge badge-outline badge-sm">{@track.language}</span>
        <span class="text-sm truncate">{@track.title}</span>
        <span class="text-xs opacity-60 uppercase">{@track.format}</span>
        <span class={["badge badge-sm", origin_class(@track.origin)]}>
          {origin_label(@track.origin)}
        </span>
      </div>

      <span
        :if={!@can_edit and @track.offset_ms != 0}
        id={"subtitle-offset-#{@media_file_id}-#{@track.track_id}"}
        class="text-xs opacity-70 sm:shrink-0"
      >
        {gettext("Offset %{offset} ms", offset: @track.offset_ms)}
      </span>

      <div :if={@can_edit} class="flex flex-wrap items-center gap-1 sm:shrink-0">
        <form
          id={"subtitle-offset-form-#{@media_file_id}-#{@track.track_id}"}
          phx-change="set_subtitle_offset"
          phx-value-media-file-id={@media_file_id}
          phx-value-track-ref={@track.track_id}
          class="join"
        >
          <button
            type="button"
            class="btn btn-xs join-item"
            phx-click="nudge_subtitle_offset"
            phx-value-media-file-id={@media_file_id}
            phx-value-track-ref={@track.track_id}
            phx-value-delta="-100"
            title={gettext("Show subtitles 100 ms earlier")}
          >
            <.icon name="hero-minus" class="w-3 h-3" />
          </button>

          <input
            type="number"
            name="offset_ms"
            value={@track.offset_ms}
            step="50"
            class="input input-xs input-bordered join-item w-20 text-center"
            aria-label={gettext("Subtitle offset in milliseconds")}
          />

          <button
            type="button"
            class="btn btn-xs join-item"
            phx-click="nudge_subtitle_offset"
            phx-value-media-file-id={@media_file_id}
            phx-value-track-ref={@track.track_id}
            phx-value-delta="100"
            title={gettext("Show subtitles 100 ms later")}
          >
            <.icon name="hero-plus" class="w-3 h-3" />
          </button>
        </form>

        <span class="text-xs opacity-50 w-6">ms</span>

        <%= if @track.origin != :embedded do %>
          <button
            type="button"
            class="btn btn-ghost btn-xs text-error"
            phx-click="delete_subtitle"
            phx-value-subtitle-id={@track.track_id}
            data-confirm={gettext("Delete this subtitle file?")}
            title={gettext("Delete subtitle")}
          >
            <.icon name="hero-trash" class="w-4 h-4" />
          </button>
        <% end %>
      </div>
    </div>
    """
  end

  defp origin_label(:embedded), do: pgettext("subtitle origin", "Embedded")
  defp origin_label(:provider), do: pgettext("subtitle origin", "Downloaded")
  defp origin_label(:sidecar), do: pgettext("subtitle origin", "Sidecar")
  defp origin_label(:upload), do: pgettext("subtitle origin", "Uploaded")
  # `origin` is a database column value threaded through a plain map, not a
  # changeset-validated struct, by the time it reaches this component. The
  # extractor already normalizes anything it does not recognize to
  # `:provider` (see `Mydia.Subtitles.Extractor.origin_atom/1`), but this
  # clause exists so a row still renders instead of raising if that mapping
  # is ever missed for some path.
  defp origin_label(_other), do: gettext("Unknown")

  defp origin_class(:embedded), do: "badge-ghost"
  defp origin_class(:provider), do: "badge-info"
  defp origin_class(:sidecar), do: "badge-neutral"
  defp origin_class(:upload), do: "badge-success"
  defp origin_class(_other), do: "badge-ghost"
end
