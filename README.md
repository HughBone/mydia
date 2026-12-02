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

- **Library and metadata.** Scans local folders and fetches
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

## Development

Mydia is an Elixir/Phoenix application. Native helpers and plugins are written
in Rust (`native/`, `plugins/`). Development runs natively on Debian/Ubuntu.
Install the toolchain once (it uses `sudo` for apt and for `/opt`/`/usr/local`):

```bash
scripts/setup-dev.sh              # add --postgres and/or --browser as needed
```

This installs:

- **Erlang/OTP and Elixir** at the versions in `.otp-version` and
  `.elixir-version`. They are checksum-verified prebuilt builds from
  `builds.hex.pm`, installed under `/opt` and linked into `/usr/local/bin`.
  Ubuntu's own packages are too old.
- **Rust**, through apt's `rustup`, at the version in `rust-toolchain.toml`,
  with the `wasm32-wasip2` target.
- **System packages from apt:** Node, sqlite, ffmpeg, chromaprint (`fpcalc`),
  inotify-tools, vainfo, fonts, and a C build toolchain.
- **`rqbit`** (the built-in torrent client) and **`wasm-tools`**, from their
  GitHub releases into `/usr/local/bin`.
- **The project itself:** Mix and npm dependencies, plus the git hooks
  (`core.hooksPath=.githooks`).

| Flag | Also installs |
| --- | --- |
| `--postgres` | PostgreSQL, a superuser role named after you, and the `mydia_dev` and `mydia_test` databases |
| `--browser` | Google Chrome and a matching chromedriver, for `./dev feature-test` |

On other systems, install the same tools by hand.

Then use the `./dev` wrapper. It loads the per-worktree environment from
`scripts/dev-env.sh`. Each git worktree gets its own ports, derived from its
path, and keeps its state in `.dev-state/`.

```bash
./dev up -d              # Migrate and start the dev server (http://localhost:<PORT>)
./dev mix ecto.migrate   # Run migrations
./dev test               # Run tests
./dev mix precommit      # Run all checks
./dev                    # List all commands (and this worktree's port)
```

`./dev up` and `./dev logs -f` show the server in the foreground or follow
its log. Run `. scripts/dev-env.sh` to get the same environment in your own
shell. To use PostgreSQL instead of SQLite, set `DATABASE_TYPE=postgres`.

The first visit to a fresh database redirects to `/setup` to create the admin
account.

Metadata comes from TMDB and TVDB through the hosted metadata relay
(`relay.mydia.dev`); no API keys are needed.

See [CONTRIBUTING.md](CONTRIBUTING.md) for the quality gates and
[TRANSLATING.md](TRANSLATING.md) for translation terminology and formatting
conventions.

## Running in production

Mydia builds into a standard Elixir release: one self-contained folder
(`_build/prod/rel/mydia/`, about 160 MB) that bundles its own Erlang runtime.
The target machine does not need Erlang, Elixir, Rust or Node. It is not a
single file: copy the whole folder and run `bin/mydia`. A release runs only
on the OS and CPU architecture it was built on (for example Linux x86_64 with
glibc), so build it on the platform you deploy to. Install `ffmpeg` on the
host for media analysis.

### Build

With the dev toolchain installed (`scripts/setup-dev.sh`) and the dev
environment loaded, the build has what it needs. `WASMEX_BUILD=1` builds the
patched Wasmex NIF from source; the first build takes several minutes.

```bash
. scripts/dev-env.sh     # sets WASMEX_BUILD=1
MIX_ENV=prod mix deps.get --only prod
MIX_ENV=prod mix compile
MIX_ENV=prod mix assets.deploy
MIX_ENV=prod mix release
```

### Run

```bash
PHX_SERVER=true \
DATABASE_PATH=/var/lib/mydia/mydia.db \
SECRET_KEY_BASE=<random, at least 64 chars> \
GUARDIAN_SECRET_KEY=<random, at least 64 chars> \
PHX_HOST=localhost PORT=4000 \
_build/prod/rel/mydia/bin/mydia start
```

| Variable | Required | Notes |
| --- | --- | --- |
| `PHX_SERVER` | yes | Without it the app boots and runs background jobs but never starts the web server. |
| `DATABASE_PATH` | yes (SQLite) | Path to the SQLite file; created on first start. |
| `SECRET_KEY_BASE` | yes | Generate once (`openssl rand -base64 48`) and keep it. |
| `GUARDIAN_SECRET_KEY` | yes | Same; changing either secret logs everyone out. |
| `PHX_HOST`, `PORT` | no | Public host name and listen port. |

Migrations run automatically at startup, after a backup of the database. On a
fresh database the first visit redirects to `/setup` to create the admin
account.

Other commands: `bin/mydia daemon` (start in the background), `bin/mydia stop`,
`bin/mydia remote` (IEx attached to the running node). User management against
a release: `MYDIA_BIN=_build/prod/rel/mydia/bin/mydia scripts/mydia-cli.sh user list`.

### Nix

Nix is not needed for development. For Nix users, `nix build .#default` builds the same release wrapped with `ffmpeg` and
`sqlite` on its `PATH` (`.#postgres` for the PostgreSQL build), and
`nix/module.nix` provides a NixOS module (`nixosModules.default`).

## License

[AGPL-3.0](LICENSE).
