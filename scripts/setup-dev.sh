#!/usr/bin/env bash
# Install everything the Mydia dev loop needs on Debian/Ubuntu, natively.
#
#   scripts/setup-dev.sh              # toolchains + system packages + project deps
#   scripts/setup-dev.sh --postgres   # also install PostgreSQL and create the dev/test DBs
#   scripts/setup-dev.sh --browser    # also install Chrome + chromedriver for ./dev feature-test
#
# Safe to re-run: every step checks what is already there.
#
# Version pins (the only places they are written):
#   .otp-version / .elixir-version   OTP major / Elixir minor
#   rust-toolchain.toml              Rust (rustup reads it on every cargo call)
#
# Ubuntu's own erlang/elixir packages are too old, so OTP and Elixir come from
# the precompiled builds on builds.hex.pm (the ones erlef/setup-beam uses),
# checksum-verified and unpacked under /opt. Everything else is apt, plus
# rustup for the pinned Rust and GitHub release binaries for rqbit/wasm-tools.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

WITH_POSTGRES=false
WITH_BROWSER=false
for arg in "$@"; do
  case "$arg" in
    --postgres) WITH_POSTGRES=true ;;
    --browser) WITH_BROWSER=true ;;
    -h | --help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

step() { printf '\n\033[0;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }

if ! command -v apt-get >/dev/null; then
  echo "This script supports Debian/Ubuntu (apt). Install the equivalents by hand on other systems; see README.md." >&2
  exit 1
fi

# shellcheck source=/dev/null
. /etc/os-release
case "$(uname -m)" in
  x86_64) DEB_ARCH=amd64; GNU_ARCH=x86_64 ;;
  aarch64 | arm64) DEB_ARCH=arm64; GNU_ARCH=aarch64 ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ── System packages ──────────────────────────────────────────────────────────
step "Installing system packages (apt)"
sudo apt-get update -qq
sudo apt-get install -y -qq \
  build-essential pkg-config git curl ca-certificates unzip jq python3 \
  libssl-dev libncurses-dev \
  sqlite3 \
  ffmpeg libchromaprint-tools vainfo \
  inotify-tools \
  fonts-liberation fonts-dejavu-core \
  rustup

if ! command -v node >/dev/null || [ "$(node -p 'process.versions.node.split(".")[0]')" -lt 20 ]; then
  sudo apt-get install -y -qq nodejs npm
fi

# ── Erlang/OTP + Elixir (builds.hex.pm) ──────────────────────────────────────
OTP_MAJOR="$(tr -d '[:space:]' < .otp-version)"
ELIXIR_MINOR="$(tr -d '[:space:]' < .elixir-version)"

# Latest build line for a prefix in a hex.pm builds.txt: "<name> <sha> <date> <sha256>"
latest_build() { curl -fsSL "$1" | grep -E "^$2" | sort -V | tail -1; }

verify() { echo "$2  $1" | sha256sum -c --quiet -; }

OTP_BUILDS="https://builds.hex.pm/builds/otp/$DEB_ARCH/$ID-$VERSION_ID"
otp_line="$(latest_build "$OTP_BUILDS/builds.txt" "OTP-$OTP_MAJOR\.[0-9.]+ " || true)"
if [ -z "$otp_line" ]; then
  echo "No OTP $OTP_MAJOR build on builds.hex.pm for $ID-$VERSION_ID/$DEB_ARCH." >&2
  exit 1
fi
read -r otp_name _ _ otp_sha <<< "$otp_line"
OTP_DIR="/opt/erlang/$otp_name"

if [ -x "$OTP_DIR/bin/erl" ]; then
  step "Erlang $otp_name already installed"
else
  step "Installing Erlang $otp_name into $OTP_DIR"
  curl -fsSL "$OTP_BUILDS/$otp_name.tar.gz" -o "$TMP/otp.tar.gz"
  verify "$TMP/otp.tar.gz" "$otp_sha"
  sudo mkdir -p "$OTP_DIR"
  sudo tar -xzf "$TMP/otp.tar.gz" -C "$OTP_DIR" --strip-components=1
  sudo "$OTP_DIR/Install" -minimal "$OTP_DIR" >/dev/null
fi

elixir_line="$(latest_build https://builds.hex.pm/builds/elixir/builds.txt "v$ELIXIR_MINOR\.[0-9]+-otp-$OTP_MAJOR " || true)"
if [ -z "$elixir_line" ]; then
  echo "No Elixir $ELIXIR_MINOR build for OTP $OTP_MAJOR on builds.hex.pm." >&2
  exit 1
fi
read -r elixir_name _ _ elixir_sha <<< "$elixir_line"
ELIXIR_DIR="/opt/elixir/${elixir_name#v}"

if [ -x "$ELIXIR_DIR/bin/elixir" ]; then
  step "Elixir $elixir_name already installed"
else
  step "Installing Elixir $elixir_name into $ELIXIR_DIR"
  curl -fsSL "https://builds.hex.pm/builds/elixir/$elixir_name.zip" -o "$TMP/elixir.zip"
  verify "$TMP/elixir.zip" "$elixir_sha"
  sudo mkdir -p "$ELIXIR_DIR"
  sudo unzip -q -o "$TMP/elixir.zip" -d "$ELIXIR_DIR"
fi

step "Linking erl/elixir/mix/iex into /usr/local/bin"
for bin in erl erlc escript epmd; do sudo ln -sf "$OTP_DIR/bin/$bin" "/usr/local/bin/$bin"; done
for bin in elixir elixirc iex mix; do sudo ln -sf "$ELIXIR_DIR/bin/$bin" "/usr/local/bin/$bin"; done

# ── Rust (rustup, pinned by rust-toolchain.toml) ─────────────────────────────
step "Installing the Rust toolchain from rust-toolchain.toml"
RUST_CHANNEL="$(sed -nE 's/^channel *= *"([^"]+)".*/\1/p' rust-toolchain.toml)"
rustup toolchain install "$RUST_CHANNEL" --profile minimal \
  --component clippy,rustfmt,rust-src --target wasm32-wasip2
rustc --version

# ── Single-binary tools from GitHub releases ─────────────────────────────────
# gh_release_asset <owner/repo> <grep -E pattern> -> download URL of the latest matching asset
gh_release_asset() {
  curl -fsSL "https://api.github.com/repos/$1/releases/latest" |
    jq -r '.assets[].browser_download_url' | grep -E "$2" | head -1
}

if command -v rqbit >/dev/null; then
  step "rqbit already installed ($(rqbit --version 2>/dev/null | head -1))"
else
  step "Installing rqbit (built-in torrent client) into /usr/local/bin"
  url="$(gh_release_asset ikatson/rqbit "/rqbit-linux-$DEB_ARCH$" || true)"
  if [ -n "$url" ]; then
    curl -fsSL "$url" -o "$TMP/rqbit"
    sudo install -m 0755 "$TMP/rqbit" /usr/local/bin/rqbit
  else
    warn "no rqbit release binary found; the built-in torrent client stays off (cargo install rqbit to add it)"
  fi
fi

if command -v wasm-tools >/dev/null; then
  step "wasm-tools already installed"
else
  step "Installing wasm-tools into /usr/local/bin"
  url="$(gh_release_asset bytecodealliance/wasm-tools "$GNU_ARCH-linux\.tar\.gz$" || true)"
  if [ -n "$url" ]; then
    curl -fsSL "$url" | tar -xz -C "$TMP"
    sudo install -m 0755 "$TMP"/wasm-tools-*/wasm-tools /usr/local/bin/wasm-tools
  else
    warn "no wasm-tools release binary found (cargo install --locked wasm-tools to add it)"
  fi
fi

# ── Optional: PostgreSQL ─────────────────────────────────────────────────────
if [ "$WITH_POSTGRES" = true ]; then
  step "Installing PostgreSQL and creating mydia_dev / mydia_test"
  sudo apt-get install -y -qq postgresql postgresql-client
  sudo systemctl enable --now postgresql 2>/dev/null || sudo service postgresql start
  # A superuser role named after you, so DATABASE_USER=$USER works over the
  # local socket and 127.0.0.1 without a password prompt.
  sudo -u postgres psql -qtc "SELECT 1 FROM pg_roles WHERE rolname='$USER'" | grep -q 1 ||
    sudo -u postgres createuser --superuser "$USER"
  sudo -u postgres psql -qc "ALTER ROLE \"$USER\" PASSWORD 'postgres'" >/dev/null
  for db in mydia_dev mydia_test; do
    sudo -u postgres psql -qtc "SELECT 1 FROM pg_database WHERE datname='$db'" | grep -q 1 ||
      sudo -u postgres createdb -O "$USER" "$db"
  done
  echo "Use it with: DATABASE_TYPE=postgres ./dev up"
fi

# ── Optional: browser for feature tests ──────────────────────────────────────
if [ "$WITH_BROWSER" = true ]; then
  step "Installing Chrome + matching chromedriver"
  sudo ./scripts/run-feature-tests.sh --setup
fi

# ── Project setup ────────────────────────────────────────────────────────────
step "Configuring git hooks (.githooks)"
git config core.hooksPath .githooks

# A fresh linked worktree copies the main checkout's compiled deps first.
./scripts/seed-worktree-build.sh

step "Fetching Mix dependencies and assets"
# shellcheck source=scripts/dev-env.sh
. ./scripts/dev-env.sh
mix local.hex --force --if-missing
mix local.rebar --force --if-missing
mix deps.get
mix assets.setup
(cd assets && npm install --no-audit --no-fund)

step "Done"
echo "Toolchain: Elixir $(elixir --version | tail -1 | cut -d' ' -f2), OTP $(erl -noshell -eval 'io:format("~s", [erlang:system_info(otp_release)]), halt().'), $(rustc --version), Node $(node --version)"
echo "Next: ./dev db.setup && ./dev up   (Phoenix on http://localhost:$PORT)"
