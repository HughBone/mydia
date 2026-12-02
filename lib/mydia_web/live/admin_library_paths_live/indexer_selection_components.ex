defmodule MydiaWeb.AdminLibraryPathsLive.IndexerSelectionComponents do
  @moduledoc """
  The library form's "Indexers" section: search every enabled indexer, or only
  the ones picked here. A Prowlarr config lists the indexers behind it, so a
  library can use some of Prowlarr's trackers and not others.
  """
  use MydiaWeb, :html

  alias Mydia.Settings.LibraryPath

  attr :form, :any, required: true
  attr :selectable_indexers, :list, default: nil, doc: "nil while loading"

  def indexer_selection(assigns) do
    selection =
      assigns.form
      |> Phoenix.HTML.Form.input_value(:indexer_selection)
      |> LibraryPath.normalize_indexer_selection()

    scope =
      case Phoenix.HTML.Form.input_value(assigns.form, :indexer_scope) do
        scope when scope in ["all", "selected"] -> scope
        _ -> if selection == %{}, do: "all", else: "selected"
      end

    assigns =
      assigns
      |> assign(:selection, selection)
      |> assign(:scope, scope)
      |> assign(:missing_ids, missing_config_ids(selection, assigns.selectable_indexers))

    ~H"""
    <div id="library-indexer-selection" class="space-y-3">
      <div class="flex items-center gap-2 text-sm font-medium text-base-content/80">
        <.icon name="hero-magnifying-glass" class="w-4 h-4" />
        <span>{gettext("Indexers")}</span>
      </div>

      <div class="join w-full">
        <input
          :for={
            {value, label} <- [
              {"all", gettext("All enabled indexers")},
              {"selected", gettext("Only selected indexers")}
            ]
          }
          id={"library-indexer-scope-#{value}"}
          type="radio"
          name={@form[:indexer_scope].name}
          value={value}
          checked={@scope == value}
          aria-label={label}
          class="join-item btn btn-sm flex-1"
        />
      </div>

      <p :if={@scope == "all"} class="text-xs text-base-content/50">
        {gettext("Searches for this library's media use every enabled indexer.")}
      </p>

      <div :if={@scope == "selected"} class="space-y-3">
        <p class="text-xs text-base-content/50">
          {gettext(
            "Automatic and manual searches for this library's media use only the indexers checked below."
          )}
        </p>

        <div :if={is_nil(@selectable_indexers)} class="flex items-center gap-2 text-sm">
          <span class="loading loading-spinner loading-sm"></span>
          {gettext("Loading indexers...")}
        </div>

        <div
          :if={@selectable_indexers == []}
          class="alert alert-warning alert-soft text-sm"
        >
          {gettext("No enabled indexers. Add one under Indexers first.")}
        </div>

        <.selectable_indexer
          :for={indexer <- @selectable_indexers || []}
          form={@form}
          indexer={indexer}
          selected={Map.get(@selection, indexer.config_id)}
        />

        <%!-- Selected configs not listed above (still loading, disabled or
             gone): kept so saving does not silently drop them. Disabled and
             deleted ones are not searched. --%>
        <%= for config_id <- @missing_ids, id <- placeholder_values(@selection[config_id]) do %>
          <input
            type="hidden"
            name={"#{@form[:indexer_selection].name}[#{config_id}][]"}
            value={id}
          />
        <% end %>
        <p :if={@selectable_indexers && @missing_ids != []} class="text-xs text-warning">
          {ngettext(
            "%{count} selected indexer is disabled or no longer exists and is skipped.",
            "%{count} selected indexers are disabled or no longer exist and are skipped.",
            length(@missing_ids)
          )}
        </p>

        <p
          :for={msg <- Keyword.get_values(@form.errors, :indexer_selection)}
          class="text-sm text-error"
        >
          {translate_error(msg)}
        </p>
      </div>
    </div>
    """
  end

  attr :form, :any, required: true
  attr :indexer, :any, required: true
  attr :selected, :list, default: nil, doc: "nil = not selected, [] = all of it"

  defp selectable_indexer(assigns) do
    assigns =
      assigns
      |> assign(
        :field_name,
        "#{assigns.form[:indexer_selection].name}[#{assigns.indexer.config_id}][]"
      )
      |> assign(:whole?, assigns.selected == [])

    ~H"""
    <div
      id={"library-indexer-#{@indexer.config_id}"}
      class="bg-base-200 rounded-lg px-4 py-3 space-y-2"
    >
      <label class="flex items-center gap-3 cursor-pointer">
        <input
          id={"library-indexer-#{@indexer.config_id}-all"}
          type="checkbox"
          name={@field_name}
          value="*"
          checked={@whole?}
          class="checkbox checkbox-primary checkbox-sm"
        />
        <span class="text-sm font-medium">{@indexer.name}</span>
        <span class="badge badge-ghost badge-sm">{@indexer.type}</span>
        <span
          :if={@indexer.type == :prowlarr && @whole?}
          class="text-xs text-base-content/50"
        >
          {gettext("all of its indexers")}
        </span>
      </label>

      <%= if @indexer.type == :prowlarr and not @whole? do %>
        <p :if={@indexer.error} class="text-xs text-error">
          {gettext("Could not list Prowlarr indexers: %{error}", error: @indexer.error)}
        </p>
        <%!-- Keep ids already chosen when Prowlarr cannot be listed. --%>
        <input
          :for={id <- (@indexer.error && @selected) || []}
          type="hidden"
          name={@field_name}
          value={id}
        />
        <div :if={@indexer.prowlarr_indexers} class="filter flex-wrap gap-1 pl-7">
          <input
            :for={sub <- @indexer.prowlarr_indexers}
            id={"library-indexer-#{@indexer.config_id}-#{sub.id}"}
            type="checkbox"
            name={@field_name}
            value={sub.id}
            checked={to_string(sub.id) in (@selected || [])}
            aria-label={sub.name}
            class="btn btn-xs"
          />
        </div>
        <p
          :if={@indexer.prowlarr_indexers == []}
          class="text-xs text-base-content/50 pl-7"
        >
          {gettext("Prowlarr has no enabled indexers.")}
        </p>
      <% end %>
    </div>
    """
  end

  defp missing_config_ids(selection, nil), do: selection |> Map.keys() |> Enum.sort()

  defp missing_config_ids(selection, selectable) do
    known =
      MapSet.new(selectable, & &1.config_id) |> MapSet.union(MapSet.new(selectable, & &1.name))

    selection |> Map.keys() |> Enum.reject(&MapSet.member?(known, &1)) |> Enum.sort()
  end

  defp placeholder_values([]), do: ["*"]
  defp placeholder_values(ids), do: ids
end
