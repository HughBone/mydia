defmodule MydiaWeb.AdminIndexersLive.Components do
  @moduledoc false
  use MydiaWeb, :html

  alias Mydia.Settings

  alias MydiaWeb.AdminIndexersLive.{
    FlareSolverrComponents,
    SearchStatsComponents,
    TrackerTermsComponents
  }

  alias MydiaWeb.IndexerComponents

  @doc """
  Renders the Indexers tab content.
  Shows the configured indexers (Prowlarr/Jackett/Newznab).
  """
  attr :display, Mydia.TimeDisplay, required: true
  attr :indexers, :list, required: true
  attr :indexer_health, :map, required: true
  attr :flaresolverr, :map, default: %{enabled: false, url: nil, configured: false, env?: false}
  attr :flaresolverr_status, :map, default: %{configured: false, status: :loading}
  attr :retesting_paused, :any, default: MapSet.new()

  attr :search_stats, :map, default: %{}
  attr :search_stats_window, :atom, default: :day
  attr :cooldowns, :map, default: %{}, doc: "indexer id => cooldown end, for those cooling down"
  attr :tracker_terms, :list, default: []

  def indexers_tab(assigns) do
    ~H"""
    <FlareSolverrComponents.flaresolverr_row
      flaresolverr={@flaresolverr}
      flaresolverr_status={@flaresolverr_status}
    />

    <%= if @indexers == [] do %>
      <div class="alert alert-info">
        <.icon name="hero-information-circle" class="w-5 h-5" />
        <span>
          {gettext("No indexers configured yet. Add a Prowlarr/Jackett connection to get started.")}
        </span>
      </div>
    <% else %>
      <div class="flex justify-end">
        <SearchStatsComponents.window_toggle window={@search_stats_window} />
      </div>
      <.admin_section
        id="indexer-connections-section"
        title={gettext("Indexer Connections")}
        icon="hero-server"
        count={length(@indexers)}
      >
        <.admin_list id="indexer-connections" items={@indexers}>
          <:row :let={indexer}>
            <.indexer_row
              indexer={indexer}
              health={Map.get(@indexer_health, indexer.id, %{status: :unknown})}
              retesting={MapSet.member?(@retesting_paused, indexer.id)}
              stats={Map.get(@search_stats, indexer.id, [])}
              cooldown={Map.get(@cooldowns, indexer.id)}
              display={@display}
            />
          </:row>
          <:empty>{gettext("No indexer connections.")}</:empty>
        </.admin_list>
      </.admin_section>
    <% end %>

    <TrackerTermsComponents.tracker_terms_section rows={@tracker_terms} />
    """
  end

  attr :indexer, :any, required: true
  attr :health, :map, required: true
  attr :retesting, :boolean, default: false
  attr :stats, :list, default: []
  attr :cooldown, DateTime, default: nil
  attr :display, Mydia.TimeDisplay, required: true

  defp indexer_row(assigns) do
    assigns =
      assigns
      |> assign(:runtime?, Settings.runtime_config?(assigns.indexer))
      |> assign(:paused, paused_indexers(assigns.health))

    ~H"""
    <.admin_row id={"indexer-#{@indexer.id}"}>
      <:title>
        {@indexer.name}
        <.env_lock_badge :if={@runtime?} />
      </:title>
      <:descriptor><span class="font-mono">{@indexer.base_url}</span></:descriptor>
      <:details :if={@paused != []}>
        <div
          id={"indexer-paused-#{@indexer.id}"}
          class="flex flex-wrap items-center gap-2 text-warning"
        >
          <.icon name="hero-pause-circle" class="w-4 h-4 shrink-0" />
          <span>
            {IndexerComponents.paused_heading(length(@paused))}: {IndexerComponents.paused_list(
              @paused
            )}
          </span>
          <button
            type="button"
            id={"indexer-retest-paused-#{@indexer.id}"}
            class="btn btn-ghost btn-xs"
            phx-click="retest_paused"
            phx-value-id={@indexer.id}
            disabled={@retesting}
          >
            <span :if={@retesting} class="loading loading-spinner loading-xs"></span>
            {gettext("Retest")}
          </button>
        </div>
      </:details>
      <:badges>
        <span class="badge badge-sm badge-outline">{format_indexer_type(@indexer.type)}</span>
        <span class={[
          "badge badge-sm badge-outline",
          if(@indexer.enabled, do: "badge-success", else: "badge-ghost")
        ]}>
          {if @indexer.enabled, do: gettext("Enabled"), else: gettext("Disabled")}
        </span>
        <span class={"badge badge-sm badge-outline #{health_status_badge_class(@health.status)}"}>
          <.icon name={health_status_icon(@health.status)} class="w-3 h-3 mr-1" />
          {health_status_label(@health.status)}
        </span>
        <SearchStatsComponents.cooldown_badge
          indexer_id={@indexer.id}
          until={@cooldown}
          display={@display}
        />
        <%= if @health.status == :unhealthy and @health[:error] do %>
          <div class="tooltip tooltip-left" data-tip={@health.error}>
            <.icon name="hero-information-circle" class="w-4 h-4 text-error" />
          </div>
        <% end %>
        <%= if @health.status == :healthy and @health[:details] && Map.get(@health.details, :version) do %>
          <div
            class="tooltip tooltip-left"
            data-tip={gettext("Version: %{version}", version: @health.details.version)}
          >
            <.icon name="hero-information-circle" class="w-4 h-4 text-success" />
          </div>
        <% end %>
        <%= if @health[:consecutive_failures] && @health.consecutive_failures > 0 do %>
          <div
            class="tooltip tooltip-left"
            data-tip={
              ngettext(
                "%{count} consecutive failure",
                "%{count} consecutive failures",
                @health.consecutive_failures
              )
            }
          >
            <.icon name="hero-exclamation-triangle" class="w-4 h-4 text-warning" />
          </div>
        <% end %>
      </:badges>
      <:actions>
        <.row_actions>
          <.row_action
            id={"test-indexer-#{@indexer.id}"}
            icon="hero-signal"
            title={gettext("Test Connection")}
            phx-click="test_indexer"
            phx-value-id={@indexer.id}
          />
          <%!-- Edit stays enabled on env rows: it converts them to database-managed. --%>
          <.row_action
            id={"edit-indexer-#{@indexer.id}"}
            icon="hero-pencil"
            title={if @runtime?, do: gettext("Convert to database-managed"), else: gettext("Edit")}
            phx-click="edit_indexer"
            phx-value-id={@indexer.id}
          />
          <.row_action
            id={"delete-indexer-#{@indexer.id}"}
            icon="hero-trash"
            title={gettext("Delete")}
            destructive
            disabled={@runtime?}
            disabled_reason={if(@runtime?, do: gettext("Cannot delete runtime-configured indexers"))}
            phx-click="delete_indexer"
            phx-value-id={@indexer.id}
            data-confirm={gettext("Are you sure you want to delete this indexer?")}
          />
        </.row_actions>
      </:actions>
      <:body>
        <SearchStatsComponents.stats_strip indexer_id={@indexer.id} summaries={@stats} />
      </:body>
    </.admin_row>
    """
  end

  @doc "The page header's Add Indexer menu."
  def header_actions(assigns) do
    ~H"""
    <div class="dropdown dropdown-end">
      <div tabindex="0" role="button" class="btn btn-sm btn-primary">
        <.icon name="hero-plus" class="w-4 h-4" /> {gettext("Add Indexer")}
        <.icon name="hero-chevron-down" class="w-3 h-3" />
      </div>
      <ul tabindex="0" class="dropdown-content z-[1] menu p-2 shadow bg-base-200 rounded-box w-64">
        <li>
          <button phx-click="new_indexer" class="flex items-start gap-3">
            <.icon name="hero-server" class="w-5 h-5 mt-0.5 opacity-60" />
            <div class="text-left">
              <div class="font-medium">{gettext("Connect to Prowlarr/Jackett")}</div>
              <div class="text-xs text-base-content/60">
                {gettext("Use an existing indexer aggregator")}
              </div>
            </div>
          </button>
        </li>
      </ul>
    </div>
    """
  end

  @doc "The page modals, shown from the LiveView assigns."
  def modals(assigns) do
    ~H"""
    <%= if assigns[:show_tracker_rule_modal] do %>
      <TrackerTermsComponents.tracker_rule_modal
        form={@tracker_rule_form}
        mode={@tracker_rule_mode}
      />
    <% end %>
    <%= if assigns[:show_flaresolverr_modal] do %>
      <MydiaWeb.AdminIndexersLive.FlareSolverrComponents.flaresolverr_modal
        form={@flaresolverr_form}
        sources={@flaresolverr_sources}
      />
    <% end %>
    <%= if assigns[:show_indexer_modal] do %>
      <MydiaWeb.AdminIndexersLive.ModalComponents.indexer_modal
        indexer_form={@indexer_form}
        indexer_mode={@indexer_mode}
        testing_indexer_connection={assigns[:testing_indexer_connection] || false}
        available_env_indexers={assigns[:available_env_indexers] || []}
        prowlarr_indexers={assigns[:prowlarr_indexers]}
        fetching_prowlarr_indexers={assigns[:fetching_prowlarr_indexers] || false}
        prowlarr_indexers_error={assigns[:prowlarr_indexers_error]}
        selected_prowlarr_indexer_ids={assigns[:selected_prowlarr_indexer_ids] || MapSet.new()}
      />
    <% end %>
    """
  end

  defp paused_indexers(health) do
    details = Map.get(health, :details) || %{}
    details |> Map.get(:paused_indexers, []) |> IndexerComponents.active_paused()
  end

  defp health_status_badge_class(:healthy), do: "badge-success"
  defp health_status_badge_class(:unhealthy), do: "badge-error"
  defp health_status_badge_class(:unknown), do: "badge-ghost"

  defp health_status_icon(:healthy), do: "hero-check-circle"
  defp health_status_icon(:unhealthy), do: "hero-x-circle"
  defp health_status_icon(:unknown), do: "hero-question-mark-circle"

  defp health_status_label(:healthy), do: gettext("Healthy")
  defp health_status_label(:unhealthy), do: gettext("Unhealthy")
  defp health_status_label(:unknown), do: gettext("Unknown")

  # Indexer kinds (prowlarr, jackett) are product names: shown as given.
  defp format_indexer_type(type) when is_atom(type) do
    type |> to_string() |> String.capitalize()
  end

  defp format_indexer_type(type), do: to_string(type)
end
