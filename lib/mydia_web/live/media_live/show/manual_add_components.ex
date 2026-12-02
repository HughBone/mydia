defmodule MydiaWeb.MediaLive.Show.ManualAddComponents do
  @moduledoc """
  The manual search dialog's "Add your own" control: a header toggle and a
  panel for grabbing a pasted magnet link or an uploaded `.torrent` file.
  Events are handled by `MydiaWeb.MediaLive.Show.ManualAddEvents`.
  """

  use Phoenix.Component
  use Gettext, backend: MydiaWeb.Gettext

  import MydiaWeb.CoreComponents, only: [icon: 1]
  import MydiaWeb.Formatters, only: [format_file_size: 1]

  alias Mydia.Downloads.ManualRelease
  alias MydiaWeb.MediaLive.Show.ManualAdd
  alias Phoenix.LiveView.JS

  @doc """
  A collapsible section under the dialog header: a one-line bar that expands
  into the magnet/torrent form.
  """
  attr :manual_add, ManualAdd, required: true
  attr :upload, Phoenix.LiveView.UploadConfig, required: true
  attr :context, :map, default: nil
  attr :media_item, Mydia.Media.MediaItem, required: true

  def manual_add_panel(assigns) do
    assigns =
      assigns
      |> assign(:entry, List.first(assigns.upload.entries))
      |> assign(:target, target(assigns.context, assigns.media_item))

    ~H"""
    <section id="manual-add-panel" class="shrink-0 border-b border-base-300">
      <button
        type="button"
        id="manual-add-toggle"
        phx-click="manual_add_toggle"
        aria-expanded={to_string(@manual_add.open?)}
        aria-controls="manual-add-body"
        class="group flex w-full items-center gap-2 px-3 py-2 text-left text-sm transition-colors hover:bg-base-200/60 sm:px-4"
      >
        <.icon name="hero-plus-circle" class="size-4 shrink-0 text-base-content/60" />
        <span class="font-medium">{gettext("Add your own")}</span>
        <span class="truncate text-xs text-base-content/50 max-sm:hidden">
          {gettext("Magnet link or .torrent file")}
        </span>
        <span class={[
          "ml-auto flex shrink-0 text-base-content/50 transition-transform duration-200",
          @manual_add.open? && "rotate-180"
        ]}>
          <.icon name="hero-chevron-down" class="size-4" />
        </span>
      </button>
      <div
        :if={@manual_add.open?}
        id="manual-add-body"
        class="flex flex-col gap-3 bg-base-200/40 px-3 pt-1 pb-3 sm:px-4"
        phx-mounted={
          JS.transition(
            {"transition ease-out duration-200", "opacity-0 -translate-y-1",
             "opacity-100 translate-y-0"},
            time: 200
          )
        }
      >
        <div class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
          <p class="min-w-0 text-xs text-base-content/60">
            {gettext("It's sent to your download client and linked to %{target}.",
              target: @target
            )}
          </p>
          <div role="tablist" class="tabs tabs-box tabs-sm shrink-0">
            <button
              type="button"
              role="tab"
              id="manual-add-tab-magnet"
              aria-selected={to_string(@manual_add.tab == :magnet)}
              class={["tab gap-1.5", @manual_add.tab == :magnet && "tab-active"]}
              phx-click="manual_add_tab"
              phx-value-tab="magnet"
            >
              <.icon name="hero-link" class="size-4" />
              {gettext("Magnet link")}
            </button>
            <button
              type="button"
              role="tab"
              id="manual-add-tab-file"
              aria-selected={to_string(@manual_add.tab == :file)}
              class={["tab gap-1.5", @manual_add.tab == :file && "tab-active"]}
              phx-click="manual_add_tab"
              phx-value-tab="file"
            >
              <.icon name="hero-document-arrow-up" class="size-4" />
              {gettext("Torrent file")}
            </button>
          </div>
        </div>

        <form
          :if={@manual_add.tab == :magnet}
          id="manual-magnet-form"
          phx-change="manual_add_validate"
          phx-submit="manual_add_grab_magnet"
          class="flex flex-col gap-1.5"
        >
          <div class="join w-full">
            <label class={[
              "input join-item w-full focus-within:z-10",
              @manual_add.error && "input-error"
            ]}>
              <.icon name="hero-link" class="size-4 shrink-0 text-base-content/50" />
              <input
                type="text"
                id="manual-magnet-input"
                name="magnet"
                value={@manual_add.magnet}
                placeholder={gettext("magnet:?xt=urn:btih:…")}
                autocomplete="off"
                spellcheck="false"
                phx-debounce="250"
                aria-label={gettext("Magnet link")}
                class="grow font-mono text-xs"
              />
            </label>
            <button
              type="submit"
              id="manual-magnet-grab"
              class="btn btn-primary join-item"
              aria-label={gettext("Grab")}
              disabled={String.trim(@manual_add.magnet) == ""}
              phx-disable-with={gettext("Grabbing…")}
            >
              <.icon name="hero-arrow-down-tray" class="size-4" />
              <span class="max-sm:hidden">{gettext("Grab")}</span>
            </button>
          </div>
          <p :if={@manual_add.error} id="manual-add-error" class="text-xs text-error">
            {@manual_add.error}
          </p>
        </form>

        <form
          :if={@manual_add.tab == :file}
          id="manual-torrent-form"
          phx-change="manual_add_validate"
          phx-submit="manual_add_grab_torrent"
          class="flex flex-col gap-1.5"
        >
          <%!-- Always rendered: the upload loses its selection if the input
               leaves the DOM. The drop zone label below opens it. --%>
          <.live_file_input
            upload={@upload}
            accept=".torrent,application/x-bittorrent"
            class="sr-only"
          />
          <%= if @entry do %>
            <div
              id="manual-torrent-selected"
              class="flex items-center gap-3 rounded-box border border-base-300 bg-base-100 p-2 pl-3"
            >
              <div class="grid size-9 shrink-0 place-items-center rounded-field bg-primary/10 text-primary">
                <.icon name="hero-document-text" class="size-5" />
              </div>
              <div class="min-w-0 flex-1">
                <p class="truncate text-sm font-medium" title={@entry.client_name}>
                  {@entry.client_name}
                </p>
                <p class="text-xs text-base-content/60">{format_file_size(@entry.client_size)}</p>
              </div>
              <button
                type="button"
                class="btn btn-ghost btn-sm btn-circle"
                phx-click="manual_add_cancel_file"
                phx-value-ref={@entry.ref}
                aria-label={gettext("Remove file")}
              >
                <.icon name="hero-x-mark" class="size-4" />
              </button>
              <button
                type="submit"
                id="manual-torrent-grab"
                class="btn btn-primary btn-sm"
                disabled={upload_errors(@upload, @entry) != []}
                phx-disable-with={gettext("Grabbing…")}
              >
                <.icon name="hero-arrow-down-tray" class="size-4" />
                {gettext("Grab")}
              </button>
            </div>
          <% else %>
            <label
              for={@upload.ref}
              id="manual-torrent-dropzone"
              phx-drop-target={@upload.ref}
              class={[
                "group flex cursor-pointer items-center gap-3 rounded-box border-2 border-dashed",
                "border-base-300 bg-base-100 px-4 py-4 transition-colors",
                "hover:border-primary/60 hover:bg-primary/5",
                "[&.phx-drop-target-active]:border-primary [&.phx-drop-target-active]:bg-primary/10"
              ]}
            >
              <div class="grid size-10 shrink-0 place-items-center rounded-full bg-base-200 text-base-content/60 transition-colors group-hover:bg-primary/15 group-hover:text-primary">
                <.icon name="hero-arrow-up-tray" class="size-5" />
              </div>
              <div class="min-w-0">
                <p class="text-sm font-medium">
                  {gettext("Drop a .torrent file here, or")}
                  <span class="link link-primary">{gettext("browse")}</span>
                </p>
                <p class="text-xs text-base-content/60">
                  {gettext("Up to %{size}", size: format_file_size(ManualRelease.max_torrent_bytes()))}
                </p>
              </div>
            </label>
          <% end %>
          <p
            :for={err <- upload_errors(@upload) ++ entry_errors(@upload, @entry)}
            class="text-xs text-error"
          >
            {upload_error_message(err)}
          </p>
          <p :if={@manual_add.error} id="manual-add-error" class="text-xs text-error">
            {@manual_add.error}
          </p>
        </form>

        <.grab_status :if={@manual_add.status} manual_add={@manual_add} />
      </div>
    </section>
    """
  end

  attr :manual_add, ManualAdd, required: true

  defp grab_status(assigns) do
    ~H"""
    <div
      id="manual-add-status"
      role="status"
      class={["alert alert-soft py-2 text-sm", status_class(@manual_add.status)]}
    >
      <%= case @manual_add.status do %>
        <% :grabbing -> %>
          <span class="loading loading-spinner loading-sm"></span>
          <span class="min-w-0 break-words">
            {gettext("Sending \"%{title}\" to your download client…", title: @manual_add.title)}
          </span>
        <% :sent -> %>
          <.icon name="hero-check-circle" class="size-5 shrink-0" />
          <span class="min-w-0 break-words">
            {gettext("\"%{title}\" was sent to your download client", title: @manual_add.title)}
          </span>
        <% :duplicate -> %>
          <.icon name="hero-information-circle" class="size-5 shrink-0" />
          <span class="min-w-0 break-words">
            {gettext("\"%{title}\" is already downloading or on disk", title: @manual_add.title)}
          </span>
        <% :failed -> %>
          <.icon name="hero-exclamation-circle" class="size-5 shrink-0" />
          <span class="min-w-0 break-words">
            {gettext("Couldn't grab \"%{title}\": %{reason}",
              title: @manual_add.title,
              reason: @manual_add.reason
            )}
          </span>
      <% end %>
    </div>
    """
  end

  # What a grab from the panel is linked to, for its hint line.
  defp target(%{type: :episode}, _media_item), do: gettext("this episode")

  defp target(%{type: :season, season_number: season}, media_item),
    do: gettext("%{title} season %{season}", title: media_item.title, season: season)

  defp target(_context, media_item), do: media_item.title

  defp status_class(:grabbing), do: "alert-info"
  defp status_class(:sent), do: "alert-success"
  defp status_class(:duplicate), do: "alert-warning"
  defp status_class(:failed), do: "alert-error"

  defp entry_errors(_upload, nil), do: []
  defp entry_errors(upload, entry), do: upload_errors(upload, entry)

  defp upload_error_message(:too_large),
    do:
      gettext("That file is larger than %{size}",
        size: format_file_size(ManualRelease.max_torrent_bytes())
      )

  defp upload_error_message(:too_many_files), do: gettext("Add one file at a time")
  defp upload_error_message(_), do: gettext("That file could not be accepted")
end
