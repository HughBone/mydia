defmodule MydiaWeb.Live.UserAuth do
  @moduledoc """
  LiveView authentication hooks.

  Provides `on_mount` hooks for LiveViews to authenticate users
  and assign current_user to the socket.
  """
  use Gettext, backend: MydiaWeb.Gettext

  import Phoenix.Component
  import Phoenix.LiveView

  alias Mydia.Accounts
  alias Mydia.Accounts.Authorization
  alias Mydia.Auth.Guardian
  alias Mydia.MediaRequests

  @doc """
  LiveView mount hook for authentication and authorization.

  Supports multiple modes:
  - `:ensure_authenticated` - Requires user to be logged in
  - `:maybe_authenticated` - Loads user if present, but doesn't require it
  - `{:ensure_role, role}` - Requires user to have a specific role
  - `:load_navigation_data` - Loads counts for navigation sidebar/layout
  - `:put_locale` - Sets the locale from the session for LiveViews outside the authenticated sessions

  Usage in LiveView:
      on_mount {MydiaWeb.Live.UserAuth, :ensure_authenticated}
      on_mount {MydiaWeb.Live.UserAuth, :maybe_authenticated}
      on_mount {MydiaWeb.Live.UserAuth, {:ensure_role, :admin}}
      on_mount {MydiaWeb.Live.UserAuth, :load_navigation_data}
  """
  def on_mount(mode, params, session, socket)

  def on_mount(:ensure_authenticated, _params, session, socket) do
    socket = mount_current_user(socket, session)

    case socket.assigns do
      %{current_user: %Mydia.Accounts.User{} = user} ->
        # Carries the user plus their media access restrictions. Every Media
        # read and write in this LiveView takes it.
        socket =
          socket
          |> assign(:current_scope, Mydia.Accounts.Scope.for_user(user))
          |> watch_access_restrictions(user)

        {:cont, socket}

      _ ->
        socket =
          socket
          |> put_flash(:error, gettext("You must be logged in to access this page"))
          |> redirect(to: "/auth/login")

        {:halt, socket}
    end
  end

  def on_mount(:maybe_authenticated, _params, session, socket) do
    {:cont, mount_current_user(socket, session)}
  end

  def on_mount({:ensure_role, required_role}, _params, session, socket) do
    socket = mount_current_user(socket, session)

    case socket.assigns do
      %{current_user: %Mydia.Accounts.User{} = user} ->
        if has_role?(user, required_role) do
          # Carries the user plus their media access restrictions. Every Media
          # read and write in this LiveView takes it.
          socket =
            socket
            |> assign(:current_scope, Mydia.Accounts.Scope.for_user(user))
            |> watch_access_restrictions(user)

          {:cont, socket}
        else
          socket =
            socket
            |> put_flash(:error, gettext("You do not have permission to access this page"))
            |> redirect(to: "/")

          {:halt, socket}
        end

      _ ->
        socket =
          socket
          |> put_flash(:error, gettext("You do not have permission to access this page"))
          |> redirect(to: "/")

        {:halt, socket}
    end
  end

  def on_mount(:put_locale, _params, session, socket) do
    {:cont, put_locale(socket, nil, session)}
  end

  def on_mount(:load_navigation_data, _params, session, socket) do
    # Subscribe to job status updates for real-time sidebar indicator
    if connected?(socket) do
      Mydia.Jobs.Broadcaster.subscribe()
      # Recount the sidebar badges when downloads, the library, reviews or
      # requests change, instead of only on the next page mount.
      MydiaWeb.NavCounts.subscribe()
    end

    # Get configured library types (for showing/hiding sidebar links)
    configured_library_types = get_configured_library_types()

    # Jobs the sidebar indicator should show. The tracker leaves out jobs too
    # short to be worth showing, and answers from memory.
    executing_jobs = Mydia.Jobs.StatusTracker.visible_jobs()

    socket =
      socket
      |> refresh_navigation_counts()
      |> assign(:configured_library_types, configured_library_types)
      |> assign(:executing_jobs, executing_jobs)
      |> assign(:current_path, nil)
      |> assign_changelog_notice()
      |> assign_preference_state(session)
      |> attach_hook(:changelog_hook, :handle_event, &handle_changelog_event/3)
      |> attach_hook(:theme_hook, :handle_event, &handle_theme_event/3)
      |> attach_hook(:jobs_status_hook, :handle_info, &handle_nav_info/2)

    # handle_params hooks only work for LiveViews mounted via live/3 in the router.
    # This on_mount also runs for non-router views (e.g. dead view rendering), so
    # we guard against the RuntimeError that would be raised in those cases.
    socket =
      try do
        attach_hook(socket, :track_current_path, :handle_params, &track_current_path/3)
      rescue
        RuntimeError -> socket
      end

    {:cont, socket}
  end

  @doc """
  Recomputes the sidebar's Movies, TV Shows and Anime counts. Called at mount and
  after library writes that can change them.
  """
  def refresh_library_counts(socket) do
    scope = socket.assigns.current_scope

    socket
    |> assign(:movie_count, Mydia.Media.count_movies(scope))
    |> assign(:tv_show_count, Mydia.Media.count_non_anime_tv_shows(scope))
    |> assign(:anime_count, Mydia.Media.count_anime(scope))
  end

  # Every sidebar count, computed at mount. `MydiaWeb.NavCounts` keeps them
  # current afterwards.
  defp refresh_navigation_counts(socket) do
    socket
    |> refresh_library_counts()
    |> assign(:downloads_count, Mydia.Downloads.count_active_downloads())
    |> assign(:import_candidate_group_count, Mydia.ImportCandidates.count_pending())
    |> assign(:pending_requests_count, pending_requests_count(socket.assigns))
  end

  defp pending_requests_count(assigns) do
    if can_manage_requests?(assigns), do: MediaRequests.count_pending_requests(), else: 0
  end

  defp can_manage_requests?(%{current_user: %Mydia.Accounts.User{} = user}),
    do: Authorization.can_manage_requests?(user)

  defp can_manage_requests?(_assigns), do: false

  # Track current path for active navigation highlighting
  defp track_current_path(_params, uri, socket) do
    path = URI.parse(uri).path
    {:cont, assign(socket, :current_path, path)}
  end

  # Sidebar PubSub updates: running jobs and count changes
  defp handle_nav_info({:jobs_status_changed, executing_jobs}, socket) do
    {:halt, assign(socket, :executing_jobs, executing_jobs)}
  end

  # The relay sends the global counts it computed once for every tab; only the
  # library totals, which depend on this viewer's access, are recounted here.
  defp handle_nav_info({:nav_counts_changed, counts}, socket) do
    pending = if can_manage_requests?(socket.assigns), do: counts.pending_requests_count, else: 0

    {:halt,
     socket
     |> refresh_library_counts()
     |> assign(:downloads_count, counts.downloads_count)
     |> assign(:import_candidate_group_count, counts.import_candidate_group_count)
     |> assign(:pending_requests_count, pending)}
  end

  defp handle_nav_info(_msg, socket) do
    {:cont, socket}
  end

  # Decide whether this user has unread release notes.
  #
  # A nil stored version means the user has never been shown the changelog,
  # which is true of every user that existed before the feature shipped and of
  # every newly created user. Those adopt the newest bundled version silently,
  # so nobody is greeted by the entire project history.
  defp assign_changelog_notice(socket) do
    case socket.assigns do
      %{current_user: %Mydia.Accounts.User{} = user} ->
        assign(socket, :changelog_notice, changelog_notice_for(user, connected?(socket)))

      _ ->
        assign(socket, :changelog_notice, nil)
    end
  end

  # The preference row is loaded once per mount for the signed-in user and
  # shared by everything that reads it. The locale comes first: TimeDisplay's
  # automatic clock depends on it.
  defp assign_preference_state(socket, session) do
    pref =
      case socket.assigns do
        %{current_user: %Mydia.Accounts.User{} = user} -> Accounts.get_user_preference!(user)
        _ -> nil
      end

    socket = put_locale(socket, pref, session)

    socket
    |> assign_theme_selection(pref)
    |> assign(:time_display, Mydia.TimeDisplay.for_user(pref, socket.assigns.locale))
  end

  # LiveView processes do not inherit the HTTP request's Gettext locale. The
  # session carries the browser locale from MydiaWeb.Plugs.Locale; the
  # preference, when it names an available locale, wins over it.
  defp put_locale(socket, pref, session) do
    preference = if pref, do: Accounts.UserPreference.interface_language(pref)
    locale = Mydia.Locale.with_preference(preference, session["locale"])
    Gettext.put_locale(MydiaWeb.Gettext, locale)
    assign(socket, :locale, locale)
  end

  # The `connected` flag gates the adoption write only. `mount/3` runs twice, and
  # writing during the dead render would burn a database write on every page load
  # for no gain. The banner decision itself is identical in both renders.
  #
  # Note the parameter is named `connected`, not `connected?`: Elixir variable
  # names cannot contain a question mark.
  defp changelog_notice_for(user, connected) do
    case Mydia.Accounts.last_seen_changelog_version(user) do
      nil ->
        if connected, do: Mydia.Accounts.mark_changelog_seen_at_latest(user)
        nil

      last_seen ->
        case Mydia.Changelog.unseen(last_seen) do
          [] ->
            nil

          [newest | older] ->
            %{version: newest.version_string, older_count: length(older)}
        end
    end
  end

  defp handle_changelog_event("dismiss_changelog", _params, socket) do
    case socket.assigns do
      %{current_user: %Mydia.Accounts.User{} = user} ->
        Mydia.Accounts.mark_changelog_seen_at_latest(user)

      _ ->
        :ok
    end

    {:halt, assign(socket, :changelog_notice, nil)}
  end

  defp handle_changelog_event(_event, _params, socket), do: {:cont, socket}

  defp assign_theme_selection(socket, pref) do
    selection =
      case pref do
        %Accounts.UserPreference{} -> Accounts.UserPreference.theme_selection(pref)
        _ -> Mydia.Accounts.Themes.default_selection()
      end

    assign(socket, :theme_selection, selection)
  end

  # The header toggle is on every page and the profile gallery sends the same
  # events, so the theme is saved here once rather than in each LiveView.
  defp handle_theme_event("set_theme_mode", %{"mode" => mode}, socket),
    do: save_theme(socket, %{"theme" => mode})

  defp handle_theme_event("update_theme_slot", %{"slot" => slot, "theme" => id}, socket)
       when slot in ["light", "dark"],
       do: save_theme(socket, %{"#{slot}_theme" => id})

  defp handle_theme_event("set_theme_radius", %{"radius" => radius}, socket),
    do: save_theme(socket, %{"radius" => radius})

  defp handle_theme_event(_event, _params, socket), do: {:cont, socket}

  defp save_theme(%{assigns: %{current_user: %Mydia.Accounts.User{} = user}} = socket, delta) do
    case user |> Accounts.get_user_preference!() |> Accounts.update_preference(delta) do
      {:ok, pref} ->
        selection = Accounts.UserPreference.theme_selection(pref)

        {:halt,
         socket
         |> assign(:theme_selection, selection)
         |> refresh_preference(pref)
         |> push_event("theme_changed", Mydia.Accounts.Themes.to_client(selection))}

      {:error, _changeset} ->
        {:halt, put_flash(socket, :error, gettext("Could not save your theme"))}
    end
  end

  defp save_theme(socket, _delta), do: {:halt, socket}

  # The profile page keeps its own copy of the preference row and merges later
  # saves into it. Left stale, its next save would write the old theme back.
  defp refresh_preference(%{assigns: %{preference: %Accounts.UserPreference{}}} = socket, pref),
    do:
      socket
      |> assign(:preference, pref)
      |> assign(:time_display, Mydia.TimeDisplay.for_user(pref, socket.assigns[:locale] || "en"))

  defp refresh_preference(socket, _pref), do: socket

  # Get a MapSet of library types that have at least one enabled library path
  defp get_configured_library_types do
    Mydia.Settings.list_library_paths()
    |> Enum.reject(& &1.disabled)
    |> Enum.map(& &1.type)
    |> MapSet.new()
  end

  # A restriction change re-navigates the page to its own URL, so everything on
  # it is re-queried under the new scope. Only routed LiveViews take part: the
  # handle_params hook is how the URL is known, and it cannot be attached to a
  # live_render child. Children are skipped; they sit inside a routed page that
  # re-navigates anyway. Attached once even when a live_session stacks
  # :ensure_authenticated with {:ensure_role, _}.
  defp watch_access_restrictions(socket, user) do
    if connected?(socket) and is_nil(socket.parent_pid) and
         not Map.get(socket.private, :access_restriction_watch, false) do
      Phoenix.PubSub.subscribe(Mydia.PubSub, Mydia.Accounts.access_restriction_topic(user.id))

      socket
      |> put_private(:access_restriction_watch, true)
      |> attach_hook(:access_restriction_uri, :handle_params, fn _params, uri, socket ->
        {:cont, assign(socket, :access_restriction_return_to, uri)}
      end)
      |> attach_hook(:access_restriction_changed, :handle_info, fn
        :access_restriction_changed, socket -> {:halt, remount_for_restriction(socket, user)}
        _other, socket -> {:cont, socket}
      end)
    else
      socket
    end
  end

  defp remount_for_restriction(socket, user) do
    case socket.assigns[:access_restriction_return_to] do
      nil ->
        assign(socket, :current_scope, Mydia.Accounts.Scope.for_user(user))

      uri ->
        %URI{path: path, query: query} = URI.parse(uri)
        push_navigate(socket, to: if(query, do: "#{path}?#{query}", else: path))
    end
  end

  # Mount the current user from the session
  defp mount_current_user(socket, session) do
    case session do
      %{"guardian_default_token" => token} ->
        case Guardian.verify_token(token) do
          {:ok, user} ->
            assign(socket, current_user: user)

          {:error, _reason} ->
            assign(socket, current_user: nil)
        end

      %{"guardian_token" => token} ->
        # Legacy key for backward compatibility
        case Guardian.verify_token(token) do
          {:ok, user} ->
            assign(socket, current_user: user)

          {:error, _reason} ->
            assign(socket, current_user: nil)
        end

      %{"user_id" => user_id} ->
        # Fallback: load user by ID if no Guardian token
        case Accounts.get_user!(user_id) do
          user -> assign(socket, current_user: user)
        end

      _ ->
        assign(socket, current_user: nil)
    end
  rescue
    Ecto.NoResultsError ->
      assign(socket, current_user: nil)
  end

  # Check if user has the required role
  defp has_role?(user, required_role) do
    role_hierarchy = %{
      "admin" => 4,
      "user" => 3,
      "readonly" => 2,
      "guest" => 1
    }

    user_level = Map.get(role_hierarchy, user.role, 0)
    required_level = Map.get(role_hierarchy, to_string(required_role), 999)

    user_level >= required_level
  end
end
