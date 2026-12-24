#!/usr/bin/env bash
# Regenerate the files derived from dependency manifests: the repairing half
# of check-generated-freshness.sh.
#
# Dependabot edits manifests and their own lockfiles and nothing else, so
# two derived artifacts go stale behind it. Each is mechanical:
#
#   deps.nix       mix2nix output of mix.lock, byte for byte
#   npmDeps.hash   fixed-output hash of assets/package-lock.json
#                  (npmDeps), in default.nix
#
# The hand-pinned Nix hashes for tailwind and heroicons are not regenerated here; bump those
# by hand.
#
# No tool here executes dependency code: mix2nix reads mix.lock, and prefetch-npm-deps
# fetches tarballs without running install scripts. dependabot-fixup.yml runs
# this on Dependabot branches and relies on that.
#
# Needs nix on PATH. Idempotent: on a fresh tree it changes nothing.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# shellcheck source=scripts/lib/npm-deps-hash.sh
source scripts/lib/npm-deps-hash.sh

nixpkgs_run() {
  local pkg="$1"; shift
  nix run "nixpkgs#$pkg" -- "$@"
}

trap 'rm -f deps.nix.tmp' EXIT

for d in .; do
  echo "$d/deps.nix <- $d/mix.lock"
  nixpkgs_run mix2nix "$d/mix.lock" > "$d/deps.nix.tmp"
  mv "$d/deps.nix.tmp" "$d/deps.nix"
done

for target in "${npm_deps_targets[@]}"; do
  read -r lockfile binding <<<"$target"
  echo "$binding.hash <- $lockfile"
  # A separate assignment, so set -e stops here when the prefetch fails
  # instead of writing an empty hash.
  computed="$(npm_deps_hash "$lockfile")"
  npm_deps_hash_write "$binding" "$computed"
done

./scripts/check-generated-freshness.sh
