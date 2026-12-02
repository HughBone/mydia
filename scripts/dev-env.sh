# shellcheck shell=bash
# Environment for the native Mydia dev loop. Sourced by ./dev and
# scripts/setup-dev.sh; source it yourself to get the same env in a shell:
#
#   . scripts/dev-env.sh
#
# Each git worktree gets its own window of ports, derived from a hash of its
# path, so parallel checkouts never collide. Anything already set in the
# environment wins, so `PORT=5000 ./dev up` pins a port.

MYDIA_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export MYDIA_ROOT

# rustup's proxies (cargo, rustc) and anything installed with `cargo install`.
for _dir in "$HOME/.cargo/bin" /usr/lib/rustup/bin; do
  case ":$PATH:" in *":$_dir:"*) ;; *) [ -d "$_dir" ] && PATH="$_dir:$PATH" ;; esac
done
unset _dir
export PATH

# Per-worktree state (torrent client data, background server pid/log). Git-ignored.
export MYDIA_DEV_STATE="$MYDIA_ROOT/.dev-state"

# ── Per-worktree deterministic ports ─────────────────────────────────────────
# First 8 hex digits of sha256(worktree path) mod 100 -> a 10-port window from 4000.
_offset=$(( 16#$(printf '%s' "$MYDIA_ROOT" | sha256sum | cut -c1-8) % 100 ))
_base=$(( 4000 + _offset * 10 ))
export PORT="${PORT:-$_base}"
export MYDIA_TORRENT_API_PORT="${MYDIA_TORRENT_API_PORT:-$(( _base + 6 ))}"
export MYDIA_TORRENT_PORT="${MYDIA_TORRENT_PORT:-$(( _base + 7 ))}"
unset _offset _base

export MYDIA_TORRENT_STATE_PATH="${MYDIA_TORRENT_STATE_PATH:-$MYDIA_DEV_STATE/rqbit}"
export MYDIA_TORRENT_DOWNLOAD_PATH="${MYDIA_TORRENT_DOWNLOAD_PATH:-$MYDIA_DEV_STATE/downloads}"

# ── Toolchain behaviour ──────────────────────────────────────────────────────
export LANG="${LANG:-C.UTF-8}"
export LC_ALL="${LC_ALL:-C.UTF-8}"
export ERL_AFLAGS="${ERL_AFLAGS:--kernel shell_history enabled}"

# Wasmex carries a local patch (patches/wasmex), so its NIF is built from
# source instead of downloading the unpatched precompiled one.
export WASMEX_BUILD=1

# Feature tests render with a pinned font set (see the file for why).
export MYDIA_FEATURE_TEST_FONTCONFIG="${MYDIA_FEATURE_TEST_FONTCONFIG:-$MYDIA_ROOT/scripts/feature-test-fonts.conf}"

# ── PostgreSQL (only under DATABASE_TYPE=postgres) ───────────────────────────
case "${DATABASE_TYPE:-}" in
  postgres | postgresql)
    export DATABASE_HOST="${DATABASE_HOST:-127.0.0.1}"
    export DATABASE_PORT="${DATABASE_PORT:-5432}"
    export DATABASE_USER="${DATABASE_USER:-$USER}"
    # :database_adapter is compile-time config, so a SQLite-compiled _build
    # reused under Postgres fails compile-env validation on every boot. Give
    # Postgres its own build root.
    export MIX_BUILD_ROOT="${MIX_BUILD_ROOT:-_build/postgres}"
    ;;
esac
