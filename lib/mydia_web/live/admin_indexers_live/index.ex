defmodule MydiaWeb.AdminIndexersLive.Index do
  use MydiaWeb, :live_view

  alias Mydia.{Indexers, Settings}
  alias Mydia.Settings.IndexerConfig
  alias Mydia.Indexers.Health, as: IndexerHealth

  require Logger
  alias Mydia.Logger, as: MydiaLogger
  alias MydiaWeb.OperationErrors

  alias MydiaWeb.AdminIndexersLive.{
    Messages,
    SearchStatsEvents,
    TrackerTermsEvents
  }

  alias MydiaWeb.IndexerComponents

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Configuration - Indexers"))
     |> assign(:retesting_paused, MapSet.new())
     |> load_data()
     |> SearchStatsEvents.attach()
     |> TrackerTermsEvents.attach()}
  end

  @impl true
  def handle_params(_params, _url, socket) do
    {:noreply, socket}
  end

  ## Handle info callbacks

  @impl true
  def handle_async({:retest_paused, id}, {:ok, result}, socket) do
    {kind, message} = IndexerComponents.retest_flash(result)
    {:noreply, finish_retest(socket, id) |> put_flash(kind, message)}
  end

  def handle_async({:retest_paused, id}, {:exit, reason}, socket) do
    Logger.error("Paused indexer retest crashed: #{inspect(reason)}")

    {:noreply,
     finish_retest(socket, id) |> put_flash(:error, gettext("Retest failed unexpectedly"))}
  end

  defp finish_retest(socket, id) do
    socket
    |> update(:retesting_paused, &MapSet.delete(&1, id))
    # Only the list and health: a retest can run for many seconds, and a full
    # load_data/1 would close any modal the user opened meanwhile.
    |> assign_indexers_and_health()
  end

  ## Indexer Events

  @impl true
  def handle_event("new_indexer", _params, socket) do
    changeset = IndexerConfig.changeset(%IndexerConfig{}, %{})

    {:noreply,
     socket
     |> assign(:show_indexer_modal, true)
     |> assign(:indexer_form, to_form(changeset))
     |> assign(:indexer_mode, :new)
     |> assign(:indexer_connection_settings, %{})
     |> assign(:testing_indexer_connection, false)
     |> assign(:available_env_indexers, Settings.list_available_env_indexers())
     |> init_prowlarr_indexer_assigns([])
     |> maybe_auto_fetch_prowlarr_indexers(changeset)}
  end

  @impl true
  def handle_event("edit_indexer", %{"id" => id}, socket) do
    indexer = Settings.get_indexer_config!(id)
    available_env_indexers = Settings.list_available_env_indexers()
    existing_indexer_ids = indexer.indexer_ids || []

    if Settings.runtime_config?(indexer) do
      matching_env =
        Enum.find(available_env_indexers, fn env ->
          env.base_url == indexer.base_url
        end)

      attrs = %{
        "name" => indexer.name,
        "type" => to_string(indexer.type),
        "enabled" => indexer.enabled,
        "priority" => indexer.priority,
        "indexer_ids" => indexer.indexer_ids,
        "categories" => indexer.categories,
        "rate_limit" => indexer.rate_limit,
        "connection_settings" => indexer.connection_settings,
        "env_name" => if(matching_env, do: matching_env.env_name, else: nil),
        "base_url" => if(matching_env, do: nil, else: indexer.base_url),
        "api_key" => if(matching_env, do: nil, else: indexer.api_key)
      }

      changeset = IndexerConfig.changeset(%IndexerConfig{}, attrs)

      {:noreply,
       socket
       |> assign(:show_indexer_modal, true)
       |> assign(:indexer_form, to_form(changeset))
       |> assign(:indexer_mode, :new)
       |> assign(:indexer_connection_settings, indexer.connection_settings || %{})
       |> assign(:testing_indexer_connection, false)
       |> assign(:available_env_indexers, available_env_indexers)
       |> init_prowlarr_indexer_assigns(existing_indexer_ids)
       |> maybe_auto_fetch_prowlarr_indexers(changeset)
       |> put_flash(
         :info,
         gettext("Converting runtime indexer to database-managed configuration")
       )}
    else
      changeset = IndexerConfig.changeset(indexer, %{})

      {:noreply,
       socket
       |> assign(:show_indexer_modal, true)
       |> assign(:indexer_form, to_form(changeset))
       |> assign(:indexer_mode, :edit)
       |> assign(:editing_indexer, indexer)
       |> assign(:indexer_connection_settings, indexer.connection_settings || %{})
       |> assign(:testing_indexer_connection, false)
       |> assign(:available_env_indexers, available_env_indexers)
       |> init_prowlarr_indexer_assigns(existing_indexer_ids)
       |> maybe_auto_fetch_prowlarr_indexers(changeset)}
    end
  end

  @impl true
  def handle_event("validate_indexer", %{"indexer_config" => params}, socket) do
    indexer =
      case socket.assigns.indexer_mode do
        :new -> %IndexerConfig{}
        :edit -> socket.assigns.editing_indexer
      end

    changeset =
      indexer
      |> IndexerConfig.changeset(merge_connection_settings(params, socket.assigns))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :indexer_form, to_form(changeset))}
  end

  @impl true
  def handle_event("save_indexer", %{"indexer_config" => params}, socket) do
    params =
      params
      |> merge_connection_settings(socket.assigns)
      |> merge_prowlarr_indexer_ids(socket.assigns)

    result =
      case socket.assigns.indexer_mode do
        :new -> Settings.create_indexer_config(params)
        :edit -> Settings.update_indexer_config(socket.assigns.editing_indexer, params)
      end

    case result do
      {:ok, _indexer} ->
        {:noreply,
         socket
         |> assign(:show_indexer_modal, false)
         |> put_flash(:info, gettext("Indexer saved successfully"))
         |> load_data()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :indexer_form, to_form(changeset))}
    end
  end

  @impl true
  def handle_event("delete_indexer", %{"id" => id}, socket) do
    indexer = Settings.get_indexer_config!(id)

    if Settings.runtime_config?(indexer) do
      {:noreply,
       socket
       |> put_flash(:error, Messages.runtime_indexer_read_only())}
    else
      case Settings.delete_indexer_config(indexer) do
        {:ok, _indexer} ->
          {:noreply,
           socket
           |> put_flash(:info, gettext("Indexer deleted successfully"))
           |> load_data()}

        {:error, error} ->
          MydiaLogger.log_error(:liveview, "Failed to delete indexer",
            error: error,
            operation: :delete_indexer,
            indexer_id: id,
            indexer_name: indexer.name,
            user_id: socket.assigns.current_user.id
          )

          error_msg = OperationErrors.user_error_message(:delete_indexer, error)
          {:noreply, put_flash(socket, :error, error_msg)}
      end
    end
  end

  @impl true
  def handle_event("close_indexer_modal", _params, socket) do
    {:noreply, assign(socket, :show_indexer_modal, false)}
  end

  @impl true
  def handle_event("fetch_prowlarr_indexers", _params, socket) do
    changeset = socket.assigns.indexer_form.source
    params = Ecto.Changeset.apply_changes(changeset)
    env_name = params.env_name

    {base_url, api_key} =
      if env_name && env_name != "" do
        {System.get_env("#{env_name}_BASE_URL"), System.get_env("#{env_name}_API_KEY")}
      else
        {params.base_url, params.api_key}
      end

    if is_nil(base_url) or base_url == "" or is_nil(api_key) or api_key == "" do
      {:noreply,
       assign(
         socket,
         :prowlarr_indexers_error,
         gettext("Base URL and API Key are required to fetch indexers")
       )}
    else
      socket = assign(socket, :fetching_prowlarr_indexers, true)
      config = %{base_url: base_url, api_key: api_key}

      case Indexers.list_prowlarr_indexers(config) do
        {:ok, indexers} ->
          {:noreply,
           socket
           |> assign(:prowlarr_indexers, indexers)
           |> assign(:fetching_prowlarr_indexers, false)
           |> assign(:prowlarr_indexers_error, nil)}

        {:error, error} ->
          error_msg =
            case error do
              %{message: msg} -> msg
              msg when is_binary(msg) -> msg
            end

          {:noreply,
           socket
           |> assign(:prowlarr_indexers, nil)
           |> assign(:fetching_prowlarr_indexers, false)
           |> assign(:prowlarr_indexers_error, error_msg)}
      end
    end
  end

  @impl true
  def handle_event("toggle_prowlarr_indexer", %{"id" => id_str}, socket) do
    id = String.to_integer(id_str)
    selected = socket.assigns.selected_prowlarr_indexer_ids

    updated =
      if MapSet.member?(selected, id),
        do: MapSet.delete(selected, id),
        else: MapSet.put(selected, id)

    {:noreply, assign(socket, :selected_prowlarr_indexer_ids, updated)}
  end

  @impl true
  def handle_event("select_all_prowlarr_indexers", _params, socket) do
    indexers = socket.assigns.prowlarr_indexers || []

    all_enabled_ids =
      indexers
      |> Enum.filter(& &1.enabled)
      |> Enum.map(& &1.id)
      |> MapSet.new()

    {:noreply, assign(socket, :selected_prowlarr_indexer_ids, all_enabled_ids)}
  end

  @impl true
  def handle_event("deselect_all_prowlarr_indexers", _params, socket) do
    {:noreply, assign(socket, :selected_prowlarr_indexer_ids, MapSet.new())}
  end

  @impl true
  def handle_event("test_indexer_connection", _params, socket) do
    changeset = socket.assigns.indexer_form.source

    if changeset.valid? do
      # Passing the IndexerConfig struct reuses the central adapter conversion
      # (Mydia.Indexers.indexer_config_to_adapter_config/1), so the unsaved test
      # probes exactly what a save would probe — including connection_settings
      # such as the Newznab API path.
      case Indexers.test_connection(Ecto.Changeset.apply_changes(changeset)) do
        {:ok, info} ->
          version = Map.get(info, :version, gettext("unknown"))

          {:noreply,
           socket
           |> assign(:testing_indexer_connection, false)
           |> put_flash(
             :info,
             gettext("Connection successful! Version: %{version}", version: version)
           )}

        {:error, error} ->
          error_msg = error.message

          {:noreply,
           socket
           |> assign(:testing_indexer_connection, false)
           |> put_flash(:error, gettext("Connection failed: %{error}", error: error_msg))}
      end
    else
      # An invalid changeset has no connection details worth probing: reassign
      # the form so the errors render, and never issue the request.
      {:noreply,
       socket
       |> assign(:testing_indexer_connection, false)
       |> assign(:indexer_form, to_form(Map.put(changeset, :action, :validate)))
       |> put_flash(
         :error,
         gettext("Fix the highlighted errors before testing the connection")
       )}
    end
  end

  @impl true
  def handle_event("test_indexer", %{"id" => id}, socket) do
    case IndexerHealth.check_health(id, force: true) do
      {:ok, %{status: :healthy} = health} ->
        details = Map.get(health, :details, %{})
        version = Map.get(details, :version, gettext("unknown"))

        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("Indexer connection successful! Version: %{version}", version: version)
         )
         |> load_data()}

      {:ok, %{status: :unhealthy, error: error}} ->
        MydiaLogger.log_warning(:liveview, "Indexer health check returned unhealthy status",
          operation: :test_indexer,
          indexer_id: id,
          error: error,
          user_id: socket.assigns.current_user.id
        )

        {:noreply,
         socket
         |> put_flash(:error, gettext("Indexer connection failed: %{error}", error: error))
         |> load_data()}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, gettext("Indexer not found"))}
    end
  end

  @impl true
  def handle_event("retest_paused", %{"id" => id}, socket) do
    if MapSet.member?(socket.assigns.retesting_paused, id) do
      {:noreply, socket}
    else
      {:noreply,
       socket
       |> update(:retesting_paused, &MapSet.put(&1, id))
       |> start_async({:retest_paused, id}, fn ->
         result = Indexers.retest_paused_prowlarr_indexers(id)
         # Re-read Prowlarr so the card shows what is still paused.
         _ = IndexerHealth.check_health(id, force: true)
         result
       end)}
    end
  end

  ## Private Helpers

  defp assign_indexers_and_health(socket) do
    indexers = Settings.list_indexer_configs()

    socket
    |> assign(:indexers, indexers)
    |> assign(:indexer_health, get_indexer_health_status(indexers))
  end

  defp load_data(socket) do
    socket
    |> assign_indexers_and_health()
    |> reload_stats()
    |> assign(:show_indexer_modal, false)
  end

  defp reload_stats(socket) do
    socket
    |> TrackerTermsEvents.reload()
    |> SearchStatsEvents.refresh()
  end

  defp get_indexer_health_status(indexers) do
    locale = Gettext.get_locale(MydiaWeb.Gettext)

    indexers
    |> Task.async_stream(
      fn indexer ->
        Gettext.put_locale(MydiaWeb.Gettext, locale)

        case IndexerHealth.check_health(indexer.id) do
          {:ok, health} ->
            {indexer.id, health}

          {:error, _} ->
            {indexer.id, %{status: :unknown, error: gettext("Unable to check health")}}
        end
      end,
      timeout: :infinity,
      max_concurrency: 10
    )
    |> Enum.map(fn {:ok, result} -> result end)
    |> Map.new()
  end

  defp maybe_auto_fetch_prowlarr_indexers(socket, changeset) do
    type = Ecto.Changeset.get_field(changeset, :type)
    env_name = Ecto.Changeset.get_field(changeset, :env_name)
    base_url = Ecto.Changeset.get_field(changeset, :base_url)
    api_key = Ecto.Changeset.get_field(changeset, :api_key)
    is_prowlarr = type == :prowlarr or type == "prowlarr"

    if is_prowlarr do
      {url, key} =
        if env_name && env_name != "" do
          {System.get_env("#{env_name}_BASE_URL"), System.get_env("#{env_name}_API_KEY")}
        else
          {base_url, api_key}
        end

      if url && url != "" && key && key != "" do
        fetch_prowlarr_indexers_sync(socket, url, key)
      else
        socket
      end
    else
      socket
    end
  end

  defp fetch_prowlarr_indexers_sync(socket, base_url, api_key) do
    socket = assign(socket, :fetching_prowlarr_indexers, true)
    config = %{base_url: base_url, api_key: api_key}

    case Indexers.list_prowlarr_indexers(config) do
      {:ok, indexers} ->
        socket
        |> assign(:prowlarr_indexers, indexers)
        |> assign(:fetching_prowlarr_indexers, false)
        |> assign(:prowlarr_indexers_error, nil)

      {:error, error} ->
        error_msg =
          case error do
            %{message: msg} -> msg
            msg when is_binary(msg) -> msg
          end

        socket
        |> assign(:prowlarr_indexers, nil)
        |> assign(:fetching_prowlarr_indexers, false)
        |> assign(:prowlarr_indexers_error, error_msg)
    end
  end

  defp init_prowlarr_indexer_assigns(socket, existing_ids) do
    selected_ids =
      (existing_ids || [])
      |> Enum.map(fn
        id when is_integer(id) ->
          id

        id when is_binary(id) ->
          case Integer.parse(id) do
            {int, ""} -> int
            _ -> nil
          end

        _ ->
          nil
      end)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    socket
    |> assign(:prowlarr_indexers, nil)
    |> assign(:fetching_prowlarr_indexers, false)
    |> assign(:prowlarr_indexers_error, nil)
    |> assign(:selected_prowlarr_indexer_ids, selected_ids)
  end

  defp merge_prowlarr_indexer_ids(params, assigns) do
    selected_ids = Map.get(assigns, :selected_prowlarr_indexer_ids, MapSet.new())
    indexer_ids = selected_ids |> MapSet.to_list() |> Enum.map(&to_string/1)
    type = params["type"]

    if type == "prowlarr",
      do: Map.put(params, "indexer_ids", indexer_ids),
      else: params
  end

  # The modal renders only a few connection settings (today just Newznab's
  # api_path), and Ecto's cast replaces the whole map with what the form
  # submitted, so merge the submitted keys over the settings the modal was
  # opened with. Keys with no input — a timeout on a row migrated from the
  # legacy Hydra indexer type, say — then survive a save instead of being
  # silently dropped. Types that render no connection-settings input at all
  # (Prowlarr, Jackett, Public) submit no such key, so the stored map has to be
  # re-attached before it reaches the changeset.
  defp merge_connection_settings(params, assigns) do
    stored = Map.get(assigns, :indexer_connection_settings, %{})

    case params do
      %{"connection_settings" => submitted} when is_map(submitted) ->
        Map.put(params, "connection_settings", Map.merge(stored, submitted))

      _ ->
        if stored == %{} do
          params
        else
          Map.put(params, "connection_settings", stored)
        end
    end
  end
end
