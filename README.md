# Mydia

Mydia is a self-hosted library manager and automated downloader for movies and
TV shows. It replaces a separate Sonarr, Radarr and Overseerr setup with a
single application.

### Comparison with the *arr stack

Running a full *arr setup typically means deploying four or five separate
services and keeping their settings in sync across each one.

| | Mydia | The *arr stack |
|---|---|---|
| Movies and TV | Single app, library and set of quality profiles | Radarr for movies and Sonarr for TV, configured separately |
| Indexers | Prowlarr, Jackett or Newznab | Prowlarr or Jackett |
| User accounts and requests | Built-in accounts, guest roles and approval workflow | Requires Overseerr or Ombi |
| Single sign-on | Built-in OIDC support | Local login, or external proxy auth |
| Configuration | Web UI, YAML file or environment variables | Web UI only |
| Debrid | Built-in providers alongside torrent and Usenet clients | Requires third-party bridge tools |

Download clients, indexers and libraries can be defined in a YAML file or
environment variables so a new install starts already configured. Settings
loaded from files or environment variables are shown in the web UI as read-only,
while remaining settings stay editable in the browser.

### Features

- **Library and metadata.** Scans local folders or S3 buckets and fetches
  posters, descriptions and episode data from TMDB and TVDB.
- **Automated downloads.** Monitors missing movies and episodes, selects
  releases matching your languages, quality profile and custom formats, and
  upgrades existing files when higher-scoring releases appear.
- **Download clients.** Connects to qBittorrent, Transmission, rqbit, SABnzbd,
  NZBGet and debrid providers, and can run a built-in rqbit torrent client.
- **Requests.** Guest users can request movies and shows for an admin to
  approve.
- **Import lists.** Syncs TMDB watchlists, popular and trending lists
  (experimental).
- **Plugins.** Runs WebAssembly plugins in a sandbox with explicit user
  approval for network hosts, events and library access.
- **Database.** Uses SQLite by default, with optional PostgreSQL support.
- **Themes and localization.** Includes 14 light and dark themes and
  community-maintained translations.

## Contributing

```bash
./dev up -d              # Start development environment
./dev mix ecto.migrate   # Run migrations
./dev mix test           # Run tests
./dev mix precommit      # Run all checks
```

See [TRANSLATING.md](TRANSLATING.md) for translation terminology and
formatting conventions.

## License

[AGPL-3.0](LICENSE).
