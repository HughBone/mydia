defmodule MydiaWeb.AutoSearchComponents do
  @moduledoc """
  The confirmation shown before any automatic search runs.

  Auto search picks a release on its own, and it can pick the wrong one, so
  every "Auto" button (movie, show, season, episode and the library bulk
  action) opens this dialog first and only searches on "Continue".
  """
  use Phoenix.Component
  use Gettext, backend: MydiaWeb.Gettext

  import MydiaWeb.CoreComponents, only: [modal: 1, icon: 1]

  attr :id, :string, required: true
  attr :show, :boolean, default: false
  attr :on_cancel, :string, required: true, doc: "event sent by Cancel, ✕ and the backdrop"
  attr :on_confirm, :string, required: true, doc: "event sent by Continue"
  attr :confirm_id, :string, required: true, doc: "DOM id of the Continue button"

  slot :inner_block, doc: "extra context shown under the warning, e.g. a batch size note"

  def auto_search_warning_modal(assigns) do
    ~H"""
    <.modal id={@id} show={@show} on_cancel={@on_cancel} box_class="max-w-md">
      <div class="flex flex-col items-center text-center gap-3 sm:flex-row sm:items-start sm:text-left sm:gap-4">
        <div class="grid place-items-center shrink-0 w-12 h-12 rounded-full bg-warning/15 text-warning">
          <.icon name="hero-beaker" class="w-6 h-6" />
        </div>
        <div class="space-y-2 min-w-0">
          <h3 class="font-bold text-lg leading-snug flex flex-wrap items-center justify-center gap-2 sm:justify-start">
            {gettext("Auto search")}
            <span class="badge badge-warning badge-sm badge-soft">{gettext("Experimental")}</span>
          </h3>
          <p class="text-base-content/80 text-sm sm:text-base">
            {gettext(
              "Auto search is experimental and could grab the wrong download. Check what it picks in your downloads, or use Manual search to choose a release yourself."
            )}
          </p>
          <div :if={@inner_block != []} class="text-sm text-base-content/70">
            {render_slot(@inner_block)}
          </div>
        </div>
      </div>

      <:actions>
        <div class="flex w-full gap-2 sm:w-auto">
          <button
            type="button"
            id={"#{@id}-cancel"}
            class="btn btn-ghost flex-1 sm:flex-none"
            phx-click={@on_cancel}
          >
            {gettext("Cancel")}
          </button>
          <button
            type="button"
            id={@confirm_id}
            class="btn btn-primary flex-1 sm:flex-none sm:min-w-24"
            phx-click={@on_confirm}
          >
            {gettext("Continue")}
          </button>
        </div>
      </:actions>
    </.modal>
    """
  end

  @doc """
  The confirmation shown before a whole-show manual search on a TV show,
  which suggests searching season by season instead.
  """
  attr :id, :string, required: true
  attr :show, :boolean, default: false
  attr :on_cancel, :string, required: true, doc: "event sent by Cancel, ✕ and the backdrop"
  attr :on_confirm, :any, required: true, doc: "event or JS sent by Continue anyway"
  attr :confirm_id, :string, required: true, doc: "DOM id of the Continue anyway button"

  def manual_search_warning_modal(assigns) do
    ~H"""
    <.modal id={@id} show={@show} on_cancel={@on_cancel} box_class="max-w-md">
      <div class="flex flex-col items-center text-center gap-3 sm:flex-row sm:items-start sm:text-left sm:gap-4">
        <div class="grid place-items-center shrink-0 w-12 h-12 rounded-full bg-warning/15 text-warning">
          <.icon name="hero-exclamation-triangle" class="w-6 h-6" />
        </div>
        <div class="space-y-2 min-w-0">
          <h3 class="font-bold text-lg leading-snug">{gettext("Search the whole show?")}</h3>
          <p class="text-base-content/80 text-sm sm:text-base">
            {gettext(
              "It's better to do a manual search season by season instead. Use the search button on each season for more accurate results."
            )}
          </p>
        </div>
      </div>

      <:actions>
        <div class="flex w-full gap-2 sm:w-auto">
          <button
            type="button"
            id={"#{@id}-cancel"}
            class="btn btn-ghost flex-1 sm:flex-none"
            phx-click={@on_cancel}
          >
            {gettext("Cancel")}
          </button>
          <button
            type="button"
            id={@confirm_id}
            class="btn btn-primary flex-1 sm:flex-none"
            phx-click={@on_confirm}
          >
            {gettext("Continue anyway")}
          </button>
        </div>
      </:actions>
    </.modal>
    """
  end
end
