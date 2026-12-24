defmodule MydiaWeb.MediaLive.Show.FindFileComponents do
  @moduledoc """
  The "Find file" dialog for a movie or episode that has no file: a folder
  browser that opens in the title's own folder (`Mydia.Library.FolderBrowser`),
  the best-ranked import candidates above it, a path search across every
  folder, and a review-mode rescan.
  """
  use Phoenix.Component
  use Gettext, backend: MydiaWeb.Gettext
  import MydiaWeb.CoreComponents
  import MydiaWeb.Formatters, only: [format_file_size: 1]

  alias Mydia.Settings.LibraryPath

  attr :title, :string, required: true
  attr :query, :string, default: ""
  attr :suggestions, :list, required: true
  attr :libraries, :list, default: []
  attr :listing, :any, default: nil
  attr :scanning, :list, default: []

  def find_file_modal(assigns) do
    assigns = assign(assigns, :searching?, String.trim(assigns.query) != "")

    ~H"""
    <div id="find-file-modal" class="modal modal-open">
      <div class="modal-box max-w-3xl flex flex-col max-h-[min(90vh,calc(100dvh-2rem-env(safe-area-inset-top,0px)-env(safe-area-inset-bottom,0px)))]">
        <h3 class="font-bold text-lg mb-1">
          {gettext("Find a file for %{title}", title: @title)}
        </h3>
        <p class="text-sm text-base-content/60 mb-4">
          {gettext("Browse your library folders, or search every folder by path.")}
        </p>

        <div class="flex flex-col sm:flex-row gap-2 mb-4">
          <form id="find-file-search" phx-change="find_file_search" class="flex-1">
            <label class="input input-bordered flex items-center gap-2 w-full">
              <.icon name="hero-magnifying-glass" class="w-4 h-4 opacity-60" />
              <input
                type="text"
                name="query"
                value={@query}
                placeholder={gettext("Search by path")}
                phx-debounce="300"
                class="grow"
              />
            </label>
          </form>
          <button
            id="find-file-scan"
            type="button"
            phx-click="find_file_scan"
            class="btn btn-outline"
            disabled={@scanning != []}
          >
            <.icon
              name="hero-arrow-path"
              class={if(@scanning != [], do: "w-4 h-4 animate-spin", else: "w-4 h-4")}
            />
            {gettext("Scan for new files")}
          </button>
        </div>

        <div :if={@scanning != []} id="find-file-scanning" class="alert alert-info mb-4 py-2">
          <span class="loading loading-spinner loading-sm"></span>
          <span class="text-sm">
            {gettext("Scanning %{libraries}...", libraries: Enum.join(@scanning, ", "))}
          </span>
        </div>

        <div class="flex-1 min-h-0 overflow-y-auto -mx-2 px-2">
          <%= if @searching? do %>
            <.search_results suggestions={@suggestions} />
          <% else %>
            <.best_matches suggestions={Enum.take(@suggestions, 3)} />
            <.folder_browser listing={@listing} libraries={@libraries} />
          <% end %>
        </div>

        <div class="modal-action mt-4">
          <button type="button" phx-click="close_find_file" class="btn btn-ghost">
            {gettext("Close")}
          </button>
        </div>
      </div>
      <div class="modal-backdrop" phx-click="close_find_file"></div>
    </div>
    """
  end

  attr :suggestions, :list, required: true

  defp search_results(assigns) do
    ~H"""
    <%= if @suggestions == [] do %>
      <div id="find-file-empty" class="text-center py-10 text-base-content/60">
        <.icon name="hero-document-magnifying-glass" class="w-10 h-10 mx-auto mb-2 opacity-40" />
        <p class="text-sm">
          {gettext("No unattached files match. Try another search, or scan for new files.")}
        </p>
      </div>
    <% else %>
      <ul id="find-file-results" class="divide-y divide-base-300">
        <.suggestion_row :for={suggestion <- @suggestions} suggestion={suggestion} />
      </ul>
    <% end %>
    """
  end

  attr :suggestions, :list, required: true

  defp best_matches(assigns) do
    ~H"""
    <section :if={@suggestions != []} id="find-file-best-matches" class="mb-4">
      <h4 class="text-xs font-semibold uppercase tracking-wide text-base-content/50 mb-1 px-2">
        {gettext("Best matches")}
      </h4>
      <ul class="divide-y divide-base-300">
        <.suggestion_row :for={suggestion <- @suggestions} suggestion={suggestion} />
      </ul>
    </section>
    """
  end

  attr :suggestion, :map, required: true

  defp suggestion_row(assigns) do
    ~H"""
    <li
      id={"find-file-candidate-#{@suggestion.candidate.id}"}
      class="py-2.5 flex items-center gap-3 hover:bg-base-200/50 transition-colors rounded px-2"
    >
      <.icon name="hero-film" class="w-5 h-5 shrink-0 text-primary/70" />
      <div class="flex-1 min-w-0">
        <div class="font-mono text-sm truncate" title={@suggestion.candidate.relative_path}>
          {Path.basename(@suggestion.candidate.relative_path)}
        </div>
        <div class="text-xs text-base-content/60 truncate">
          {folder(@suggestion.candidate)} · {format_file_size(@suggestion.candidate.size)}
        </div>
        <div :if={@suggestion.reasons != []} class="flex flex-wrap gap-1 mt-1">
          <span :for={reason <- @suggestion.reasons} class="badge badge-sm badge-ghost">
            {reason_label(reason)}
          </span>
        </div>
      </div>
      <.attach_button candidate_id={@suggestion.candidate.id} />
    </li>
    """
  end

  attr :listing, :any, required: true
  attr :libraries, :list, required: true

  defp folder_browser(assigns) do
    ~H"""
    <section id="find-file-browser" class="rounded-box border border-base-300 overflow-hidden">
      <div class="flex items-center gap-1 bg-base-200 px-3 py-2 text-sm min-w-0">
        <.icon name="hero-server-stack" class="w-4 h-4 shrink-0 opacity-60" />
        <%= if @listing do %>
          <div class="breadcrumbs py-0 text-sm min-w-0">
            <ul>
              <li class="font-medium">{library_label(@listing.library_path)}</li>
              <li :for={segment <- path_segments(@listing.dir)} class="truncate">{segment}</li>
            </ul>
          </div>
        <% else %>
          <span class="font-medium">{gettext("Libraries")}</span>
        <% end %>
      </div>

      <ul class="divide-y divide-base-300">
        <%= if @listing do %>
          <li>
            <button
              id="find-file-up"
              type="button"
              phx-click="find_file_up"
              class="w-full flex items-center gap-3 px-3 py-2 text-left hover:bg-base-200/60 transition-colors"
            >
              <.icon name="hero-arrow-uturn-up" class="w-5 h-5 shrink-0 opacity-60" />
              <span class="font-mono text-sm">..</span>
            </button>
          </li>

          <li :if={@listing.error} id="find-file-folder-error" class="px-3 py-3">
            <div class="alert alert-warning py-2 text-sm">
              <.icon name="hero-exclamation-triangle" class="w-4 h-4" />
              {gettext("This folder could not be read.")}
            </div>
          </li>

          <li :for={name <- @listing.folders}>
            <button
              id={"find-file-folder-#{dom_key(name)}"}
              type="button"
              phx-click="find_file_open_folder"
              phx-value-name={name}
              class="group w-full flex items-center gap-3 px-3 py-2 text-left hover:bg-base-200/60 transition-colors"
            >
              <.icon name="hero-folder" class="w-5 h-5 shrink-0 text-warning/80" />
              <span class="flex-1 min-w-0 truncate text-sm">{name}</span>
              <.icon
                name="hero-chevron-right"
                class="w-4 h-4 opacity-30 group-hover:opacity-70 group-hover:translate-x-0.5 transition"
              />
            </button>
          </li>

          <.file_row :for={entry <- @listing.files} entry={entry} />

          <li
            :if={!@listing.error and @listing.folders == [] and @listing.files == []}
            id="find-file-folder-empty"
            class="px-3 py-8 text-center text-sm text-base-content/60"
          >
            {gettext("No folders or video files here.")}
          </li>
        <% else %>
          <li :for={library_path <- @libraries}>
            <button
              id={"find-file-library-#{library_path.id}"}
              type="button"
              phx-click="find_file_library"
              phx-value-id={library_path.id}
              class="group w-full flex items-center gap-3 px-3 py-2 text-left hover:bg-base-200/60 transition-colors"
            >
              <.icon name="hero-server-stack" class="w-5 h-5 shrink-0 text-primary/70" />
              <span class="flex-1 min-w-0">
                <span class="block text-sm font-medium truncate">{library_label(library_path)}</span>
                <span class="block text-xs font-mono text-base-content/50 truncate">
                  {library_path.path}
                </span>
              </span>
              <.icon name="hero-chevron-right" class="w-4 h-4 opacity-30 group-hover:opacity-70" />
            </button>
          </li>
          <li
            :if={@libraries == []}
            class="px-3 py-8 text-center text-sm text-base-content/60"
          >
            {gettext("No library can hold this file.")}
          </li>
        <% end %>
      </ul>
    </section>
    """
  end

  attr :entry, :any, required: true

  defp file_row(assigns) do
    ~H"""
    <li
      id={"find-file-entry-#{dom_key(@entry.name)}"}
      class={[
        "flex items-center gap-3 px-3 py-2",
        @entry.status == :attachable && "hover:bg-base-200/60 transition-colors"
      ]}
    >
      <.icon
        name="hero-film"
        class={
          if(@entry.status == :attachable,
            do: "w-5 h-5 shrink-0 text-primary/70",
            else: "w-5 h-5 shrink-0 opacity-40"
          )
        }
      />
      <div class="flex-1 min-w-0">
        <div
          class={[
            "font-mono text-sm truncate",
            @entry.status != :attachable && "text-base-content/50"
          ]}
          title={@entry.name}
        >
          {@entry.name}
        </div>
        <div class="text-xs text-base-content/50">{format_file_size(@entry.size)}</div>
      </div>
      <%= case @entry.status do %>
        <% :attachable -> %>
          <.attach_button candidate_id={@entry.candidate_id} />
        <% :owned -> %>
          <span class="badge badge-sm badge-ghost">{gettext("In library")}</span>
        <% :busy -> %>
          <span class="badge badge-sm badge-ghost">{gettext("Busy")}</span>
        <% :unscanned -> %>
          <span
            class="badge badge-sm badge-outline tooltip tooltip-left"
            data-tip={gettext("Scan for new files to attach this one")}
          >
            {gettext("Not scanned")}
          </span>
      <% end %>
    </li>
    """
  end

  attr :candidate_id, :any, required: true

  defp attach_button(assigns) do
    ~H"""
    <button
      id={"find-file-attach-#{@candidate_id}"}
      type="button"
      phx-click="attach_found_file"
      phx-value-candidate-id={@candidate_id}
      class="btn btn-primary btn-sm shrink-0"
    >
      {gettext("Attach")}
    </button>
    """
  end

  defp library_label(library_path), do: LibraryPath.display_name(library_path)

  defp path_segments(""), do: []
  defp path_segments(dir), do: Path.split(dir)

  # Names can hold any character; a hash keeps DOM ids valid and stable.
  defp dom_key(name), do: :erlang.phash2(name) |> Integer.to_string(36)

  defp folder(candidate) do
    dir = Path.dirname(candidate.relative_path)
    root = candidate.library_path.path
    if dir == ".", do: root, else: Path.join(root, dir)
  end

  defp reason_label(:same_provider), do: gettext("Parked from this title")

  defp reason_label({:title, similarity}),
    do: gettext("Title %{percent}%", percent: round(similarity * 100))

  defp reason_label({:year, year}), do: Integer.to_string(year)
  defp reason_label({:episode, season, episode}), do: "S#{pad(season)}E#{pad(episode)}"

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")
end
