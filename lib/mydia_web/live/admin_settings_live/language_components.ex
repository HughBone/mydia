defmodule MydiaWeb.AdminSettingsLive.LanguageComponents do
  @moduledoc """
  The Language section of Admin Settings. Values and writes live in
  `MydiaWeb.AdminSettingsLive.LanguageSettings`.
  """
  use MydiaWeb, :html

  alias MydiaWeb.AdminSettingsLive.LanguageSettings

  attr :settings, :map, required: true

  def language_section(assigns) do
    ~H"""
    <.admin_section id="language-settings" title={gettext("Language")} icon="hero-language">
      <.form for={%{}} id="language-settings-form" phx-change="save_language_settings">
        <div class="bg-base-200 rounded-box divide-y divide-base-300">
          <.language_row
            id="language-row-download-audio"
            label={gettext("Download audio")}
            key="downloads.audio_language"
            source={@settings["downloads.audio_language"].source}
            description={
              gettext(
                "Search and upgrades prefer releases with this audio. Choosing a language prefers that dub and falls back to the original. Each show can override this."
              )
            }
          >
            <.download_audio_control setting={@settings["downloads.audio_language"]} />
          </.language_row>

          <.language_row
            id="language-row-subtitles"
            label={gettext("Subtitle languages")}
            key="downloads.subtitle_language"
            source={@settings["downloads.subtitle_language"].source}
            description={
              gettext(
                "Subtitles fetched for your files, and the languages subtitle search starts with."
              )
            }
            stacked
          >
            <.subtitle_languages_control setting={@settings["downloads.subtitle_language"]} />
          </.language_row>

          <.language_row
            id="language-row-metadata"
            label={gettext("Metadata language")}
            key="metadata.language"
            source={@settings["metadata.language"].source}
            description={
              gettext(
                "Locale sent to TMDB/TVDB through the metadata relay (ISO 639-1 like \"de\" or BCP 47 like \"de-DE\"). Affects displayed titles, descriptions, and posters."
              )
            }
          >
            <.metadata_language_control setting={@settings["metadata.language"]} />
          </.language_row>

          <.language_row
            id="language-row-ui"
            label={gettext("Interface language")}
            key="ui.default_locale"
            source={@settings["ui.default_locale"].source}
            description={
              gettext(
                "Used when a user picks Automatic and their browser asks for no language Mydia has."
              )
            }
          >
            <.ui_language_control setting={@settings["ui.default_locale"]} />
          </.language_row>
        </div>
      </.form>
    </.admin_section>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :key, :string, required: true
  attr :source, :atom, required: true
  attr :description, :string, required: true
  attr :stacked, :boolean, default: false
  slot :inner_block, required: true

  defp language_row(assigns) do
    ~H"""
    <div id={@id} class="p-3 sm:p-4">
      <div class={[
        "flex",
        if(@stacked,
          do: "flex-col gap-3",
          else: "flex-col sm:flex-row sm:items-center gap-2 sm:gap-4"
        )
      ]}>
        <div class="flex-1 min-w-0">
          <div class="font-medium flex items-center gap-2 flex-wrap">
            {@label}
            <.config_source_badge source={@source} />
          </div>
          <div class="text-xs opacity-50 font-mono truncate">{@key}</div>
          <div class="text-xs opacity-60 mt-1">{@description}</div>
        </div>
        <div class={if(@stacked, do: "", else: "sm:ml-auto")}>
          {render_slot(@inner_block)}
        </div>
      </div>
    </div>
    """
  end

  attr :setting, :map, required: true

  defp download_audio_control(assigns) do
    current = assigns.setting.value
    none = if is_nil(current), do: [{"", gettext("No preference")}], else: []

    assigns =
      assign(
        assigns,
        :options,
        none ++
          [
            {"original", gettext("Original language")}
            | LanguageSettings.language_options(current)
          ]
      )

    ~H"""
    <select
      id="language-download-audio"
      name="download_audio_language"
      class="select select-sm select-bordered w-full sm:w-56"
      disabled={@setting.source == :env}
    >
      <option
        :for={{value, label} <- @options}
        value={value}
        selected={value == (@setting.value || "")}
      >
        {label}
      </option>
    </select>
    """
  end

  attr :setting, :map, required: true

  # Same chip set as the subtitle search modal: the common languages plus any
  # selected one outside them, with the rest behind a picker. Subtitle search
  # needs a language to fetch, so the last selected chip is disabled and
  # resubmitted by a hidden input (a disabled checkbox is never sent).
  defp subtitle_languages_control(assigns) do
    selected = assigns.setting.value
    common = MydiaWeb.Languages.common()
    common_codes = Enum.map(common, &elem(&1, 0))

    chips =
      common ++
        (selected
         |> Enum.reject(&(&1 in common_codes))
         |> Enum.map(&{&1, MydiaWeb.Languages.name(&1)}))

    chip_codes = Enum.map(chips, &elem(&1, 0))

    assigns =
      assigns
      |> assign(:selected, selected)
      |> assign(:label, gettext("Subtitle languages"))
      |> assign(:field, "subtitle_language")
      |> assign(:chips, chips)
      |> assign(
        :more,
        Enum.reject(MydiaWeb.Languages.all(), fn {code, _} -> code in chip_codes end)
      )
      |> assign(:locked?, assigns.setting.source == :env)

    ~H"""
    <div class="flex flex-wrap items-center gap-2 justify-start">
      <div class="filter" role="group" aria-label={@label}>
        <%= for {code, label} <- @chips do %>
          <input
            :if={not @locked? and @selected == [code]}
            type="hidden"
            name={"#{@field}[]"}
            value={code}
          />
          <input
            id={"language-#{@field}-#{code}"}
            class="btn btn-sm"
            type="checkbox"
            name={"#{@field}[]"}
            value={code}
            aria-label={label}
            checked={code in @selected}
            disabled={@locked? or @selected == [code]}
          />
        <% end %>
      </div>
      <select
        :if={@more != []}
        id={"language-#{@field}-add"}
        name={"#{@field}_add"}
        class="select select-sm select-bordered w-40"
        disabled={@locked?}
      >
        <option value="" selected>{gettext("More languages")}</option>
        <option :for={{code, label} <- @more} value={code}>{label}</option>
      </select>
    </div>
    """
  end

  attr :setting, :map, required: true

  defp metadata_language_control(assigns) do
    ~H"""
    <input
      id="language-metadata-language"
      type="text"
      name="metadata_language"
      value={@setting.value}
      placeholder="en-US"
      phx-debounce="blur"
      disabled={@setting.source == :env}
      class="input input-sm input-bordered w-full sm:w-44 font-mono"
    />
    """
  end

  attr :setting, :map, required: true

  defp ui_language_control(assigns) do
    assigns = assign(assigns, :locales, Mydia.Locale.available())

    ~H"""
    <select
      id="language-ui-language"
      name="ui_language"
      disabled={@setting.source == :env}
      class="select select-sm select-bordered w-full sm:w-44"
    >
      <option :for={l <- @locales} value={l.code} selected={l.code == @setting.value}>
        {l.native_name}
      </option>
    </select>
    """
  end
end
