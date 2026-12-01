defmodule MydiaWeb.Router do
  use MydiaWeb, :router
  use ErrorTracker.Web, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug MydiaWeb.Plugs.Locale
    plug MydiaWeb.Plugs.GridDensityCookie
    plug :fetch_live_flash
    plug :put_root_layout, html: {MydiaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  # Plugin page frames: authenticated by a signed frame token, not the session.
  # No session, CSRF or default browser headers: the controller sets its own
  # CSP and CORS for the sandboxed, opaque-origin iframe.
  pipeline :plugin_frame do
    plug :fetch_query_params
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug :fetch_session
  end

  # Authentication pipeline - verifies JWT tokens from session or header
  pipeline :auth do
    plug MydiaWeb.Plugs.AuthPipeline
    plug MydiaWeb.Plugs.UserLocale
  end

  # Require authenticated user
  pipeline :require_authenticated do
    plug MydiaWeb.Plugs.EnsureAuthenticated
  end

  # Require admin role
  pipeline :require_admin do
    plug MydiaWeb.Plugs.EnsureRole, :admin
  end

  # API authentication pipeline: session, bearer access token, or API key.
  pipeline :api_auth do
    plug MydiaWeb.Plugs.AuthPipeline
    plug MydiaWeb.Plugs.ApiAuth
  end

  # Library API pipeline - API keys only, supplied as a header.
  #
  # Deliberately does NOT reuse :api_auth: that pipeline accepts a Guardian
  # session, a bearer token, and the `api_key` query parameter, and this
  # endpoint can add and remove media. See MydiaWeb.Plugs.LibraryApiAuth.
  pipeline :library_api do
    plug :accepts, ["json"]
    plug MydiaWeb.Plugs.LibraryApiAuth
    plug MydiaWeb.Plugs.LibraryApiContext
  end

  # External-player stream links (see MydiaWeb.StreamLink). No pipeline on
  # purpose: VLC, mpv and the OS video app send no cookie and no
  # Authorization header, so no auth pipeline applies. The signed token in
  # the path is the credential, and the controller re-authorizes on every request.
  scope "/", MydiaWeb do
    get "/stream/:token/:filename", StreamLinkController, :show
  end

  # Health check endpoint (no authentication required)
  scope "/", MydiaWeb do
    pipe_through :api

    get "/health", HealthController, :check
  end

  # Prometheus scrape endpoint (no authentication, off unless
  # MYDIA_METRICS_ENABLED). No pipeline: :api's accepts ["json"] would answer
  # Prometheus's Accept header with 406.
  scope "/", MydiaWeb do
    get "/metrics", MetricsController, :index
  end

  # First-time setup (no authentication required)
  scope "/", MydiaWeb do
    pipe_through :browser

    live "/setup", FirstTimeSetupLive.Index, :index
  end

  # Linking SSO to the signed-in account. Its own scope because the /auth
  # scope below runs only :browser and so never knows who is signed in.
  # Declared before that scope so its dynamic "/:provider" routes cannot
  # shadow these.
  scope "/auth/oidc", MydiaWeb do
    pipe_through [:browser, :auth, :require_authenticated]

    # POST, not GET: starting a link changes state, and :browser's
    # protect_from_forgery only checks non-GET requests. A GET would let a
    # cross-site <img> start a link to whatever IdP session the browser holds.
    post "/link", AuthController, :link
    delete "/link", AuthController, :unlink
  end

  # Authentication routes
  scope "/auth", MydiaWeb do
    pipe_through :browser

    # Local authentication
    get "/login", SessionController, :new
    get "/local/login", SessionController, :new
    post "/local/login", SessionController, :create
    get "/login/totp", SessionController, :totp_new
    post "/login/totp", SessionController, :totp_create
    # Passkeys (JSON, called by assets/js/hooks/passkey.mjs). Declared before
    # the dynamic "/:provider" routes below.
    post "/passkey/options", PasskeyController, :options
    post "/passkey/login", PasskeyController, :login
    post "/login/totp/passkey-options", SessionController, :totp_passkey_options
    post "/login/totp/passkey", SessionController, :totp_passkey

    # Auto-login (for first-time setup)
    get "/auto-login", AuthController, :auto_login

    # Logout. Must be declared before the dynamic "/:provider" route below,
    # or Phoenix's declaration-order matcher shadows it: "/:provider" matches
    # "/auth/logout" first and dispatches to request/2 instead of logout/2,
    # leaving every session (and its Guardian JWT) unrevoked. This is the
    # ONLY logout affordance in the app -- there is no other route, no
    # GraphQL logout mutation, and no other UI control that ends a session.
    get "/logout", AuthController, :logout

    # OIDC authentication
    get "/:provider", AuthController, :request
    get "/:provider/callback", AuthController, :callback
    post "/:provider/callback", AuthController, :callback
  end

  scope "/plugins/:slug/app", MydiaWeb do
    pipe_through :plugin_frame

    options "/", PluginPageController, :preflight
    options "/*path", PluginPageController, :preflight
    get "/", PluginPageController, :serve
    post "/", PluginPageController, :serve
    get "/*path", PluginPageController, :serve
    post "/*path", PluginPageController, :serve
  end

  # Authenticated redirect routes
  scope "/", MydiaWeb do
    pipe_through [:browser, :auth, :require_authenticated]

    # Redirect /preferences to /profile (merged pages)
    get "/preferences", RedirectController, :profile

    # Thumbnails for the poster picker's "From folder" tab. Any editor may
    # open the picker, so the controller checks can_update_media? itself.
    get "/media/:id/poster-candidates/:library_path_id/*path",
        PosterCandidateController,
        :show
  end

  # Authenticated LiveView routes
  scope "/", MydiaWeb do
    pipe_through [:browser, :auth, :require_authenticated]

    live_session :authenticated,
      on_mount: [
        {MydiaWeb.Live.UserAuth, :ensure_authenticated},
        {MydiaWeb.Live.UserAuth, :load_navigation_data},
        MydiaWeb.Live.ComponentFlash
      ] do
      live "/", DashboardLive.Index, :index
      live "/discover", DiscoverLive.Index, :index
      live "/media/:id", MediaLive.Show, :show
      live "/movies", MediaLive.Index, :movies
      live "/movies/:id", MediaLive.Show, :show
      live "/tv", MediaLive.Index, :tv_shows
      live "/tv/:id", MediaLive.Show, :show
      live "/sections/new", SectionLive.New, :new
      live "/sections/:id", MediaLive.Index, :section
      live "/import", ImportMediaLive.Index, :index
      live "/review", ImportMediaLive.Index, :index
      live "/search", SearchLive.Index, :index
      live "/downloads", DownloadsLive.Index, :index
      live "/calendar", CalendarLive.Index, :index
      live "/activity", ActivityLive.Index, :index

      # Collections
      live "/collections", CollectionLive.Index, :index
      live "/collections/:id", CollectionLive.Show, :show

      # Guest request routes
      live "/requests", MyRequestsLive.Index, :index

      # User profile and preferences (merged into one page)
      live "/profile", ProfileLive.Index, :index

      # Bundled release notes
      live "/changelog", ChangelogLive.Index, :index

      # Integrations (third-party plugin connections)
      live "/integrations", IntegrationsLive.Index, :index

      # Plugin pages (surfaces:page)
      live "/plugins/:slug", PluginPageLive.Show, :show
      live "/plugins/:slug/activity", PluginPageLive.Activity, :index
    end
  end

  # Admin redirect routes (before live_session for proper matching)
  scope "/admin", MydiaWeb do
    pipe_through [:browser, :auth, :require_authenticated, :require_admin]

    get "/", RedirectController, :admin

    # Admin pages lived under /admin/config until they moved to flat
    # /admin/<slug> URLs. These keep old bookmarks working.
    get "/config", RedirectController, :legacy_admin_config_root
    get "/config/*slug", RedirectController, :legacy_admin_config
  end

  # Admin LiveView routes
  scope "/admin", MydiaWeb do
    pipe_through [:browser, :auth, :require_authenticated, :require_admin]

    live_session :admin,
      on_mount: [
        {MydiaWeb.Live.UserAuth, :ensure_authenticated},
        {MydiaWeb.Live.UserAuth, {:ensure_role, :admin}},
        {MydiaWeb.Live.UserAuth, :load_navigation_data}
      ] do
      live "/status", AdminSystemLive.Index, :index
      live "/settings", AdminSettingsLive.Index, :index
      live "/quality", AdminQualityProfilesLive.Index, :index
      live "/custom-formats", AdminCustomFormatsLive.Index, :index
      live "/clients", AdminDownloadClientsLive.Index, :index
      live "/indexers", AdminIndexersLive.Index, :index
      live "/subtitle-providers", AdminSubtitleProvidersLive, :index
      live "/library-paths", AdminLibraryPathsLive.Index, :index
      live "/duplicates", AdminDuplicatesLive.Index, :index
      live "/trash", AdminTrashLive.Index, :index
      live "/media-servers", AdminMediaServersLive.Index, :index
      live "/storage-backends", AdminStorageBackendsLive.Index, :index
      live "/plugins", AdminPluginsLive.Index, :index
      live "/path-mappings", AdminPathMappingsLive.Index, :index
      live "/api-keys", AdminApiKeysLive.Index, :index
      live "/import-lists", AdminImportListsLive.Index, :index
      live "/jobs", JobsLive.Index, :index
      live "/requests", AdminRequestsLive.Index, :index
      live "/users", AdminUsersLive.Index, :index
      live "/release-blacklist", AdminReleaseBlacklistLive.Index, :index
    end
  end

  # ErrorTracker dashboard - admin only
  scope "/admin" do
    pipe_through [:browser, :auth, :require_authenticated, :require_admin]
    error_tracker_dashboard("/errors")
  end

  # API routes - authenticated with JWT or API key
  scope "/api/v1", MydiaWeb.Api do
    pipe_through [:api, :api_auth, :require_authenticated]

    # Download clients
    get "/downloads/clients", DownloadClientController, :index
    get "/downloads/clients/:id", DownloadClientController, :show
    post "/downloads/clients/:id/test", DownloadClientController, :test
    post "/downloads/clients/refresh", DownloadClientController, :refresh

    # Indexers
    get "/indexers", IndexerController, :index
    get "/indexers/:id", IndexerController, :show
    post "/indexers/:id/test", IndexerController, :test
    post "/indexers/:id/reset-failures", IndexerController, :reset_failures
    post "/indexers/refresh", IndexerController, :refresh

    # Media items
    get "/media/:id", MediaController, :show
    post "/media/:id/match", MediaController, :match
  end

  # API routes - admin only
  scope "/api/v1", MydiaWeb.Api do
    pipe_through [:api, :api_auth, :require_authenticated, :require_admin]

    # Configuration management
    get "/config", ConfigController, :index
    get "/config/:key", ConfigController, :show
    put "/config/:key", ConfigController, :update
    delete "/config/:key", ConfigController, :delete
    post "/config/test-connection", ConfigController, :test_connection

    # Library catalog export (JSON/CSV download)
    get "/library/export", LibraryExportController, :show
  end

  # Library API - a GraphQL schema with its own authentication.
  #
  # No GraphiQL route is mounted here. Absinthe.Plug.GraphiQL cannot reach an
  # authenticated principal: the browser's initial GET carries no x-api-key and
  # cannot set one before the shell loads, and mounting it without the pipeline
  # would offer a UI whose every query fails closed to "forbidden".
  scope "/api/library" do
    pipe_through :library_api

    forward "/graphql", Absinthe.Plug,
      schema: MydiaWeb.LibrarySchema,
      analyze_complexity: true,
      max_complexity: 2000
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:mydia, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: MydiaWeb.Telemetry
    end
  end
end
