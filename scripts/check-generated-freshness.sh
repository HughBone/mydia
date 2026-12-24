#!/usr/bin/env bash
# Assert that generated artifacts still agree with the manifests they came from.
#
# This exists because a Dependabot pull request once auto-merged, bumping a
# manifest and leaving something generated from it behind, and the Nix build
# failed for five days.
#
# It was not mis-evaluated. The jobs that caught this class at
# the time, `CI / Nix` and the since-retired `CI / Player E2E`, did not run on
# pull requests at all, so a green rollup was true and meaningless. These
# checks are the cheap part of those jobs, hoisted to where a pull request can
# see them.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

status=0

fail() {
  echo "FAIL: $*" >&2
  status=1
}

# --- Nix pins and Elixir/asset manifests -------------------------------------
#
# default.nix and deps.nix pin versions and hashes that must
# stay in lockstep with mix.lock and assets/package.json. Because the NixOS VM
# and package tests run on master push only, a mismatch here passes PR CI and
# breaks master CI once merged.
if [ -f default.nix ] && [ -f mix.lock ] && [ -f assets/package.json ]; then
  if command -v python3 >/dev/null 2>&1; then
    if ! err="$(python3 - << 'PYEOF' 2>&1
import re, sys

status = 0

with open("default.nix") as f:
    nix_text = f.read()
with open("mix.lock") as f:
    mix_lock = f.read()
with open("assets/package.json") as f:
    pkg_json = f.read()

tailwind_pin = re.search(r'tailwindVersion\s*=\s*"([^"]+)"', nix_text)
tailwind_pkg = re.search(r'"tailwindcss":\s*"[\^~=]*([^"]+)"', pkg_json)
if tailwind_pin and tailwind_pkg and tailwind_pin.group(1) != tailwind_pkg.group(1):
    print(f"tailwind version mismatch: default.nix ({tailwind_pin.group(1)}) != assets/package.json ({tailwind_pkg.group(1)})")
    status = 1

import os

# deps.nix beside the mix.lock it was generated from.
for project in ["."]:
    lock_path = os.path.normpath(os.path.join(project, "mix.lock"))
    deps_path = os.path.normpath(os.path.join(project, "deps.nix"))
    if not os.path.exists(deps_path):
        continue

    with open(lock_path) as f:
        lock_text = f.read()
    with open(deps_path) as f:
        deps_nix = f.read()

    mix_deps = {}
    for m in re.finditer(r'"([a-zA-Z0-9_]+)":\s*\{:hex,\s*:[a-zA-Z0-9_]+,\s*"([^"]+)",.*?\"hexpm\",\s*"([^"]+)"\}', lock_text):
        mix_deps[m.group(1)] = (m.group(2), m.group(3))

    nix_deps = {}
    for m in re.finditer(r'^\s*([a-zA-Z0-9_]+)\s*=\s*build(?:Mix|Rebar3|ErlangMk)\s+rec\s*\{', deps_nix, re.MULTILINE):
        name = m.group(1)
        start = m.end()
        end = deps_nix.find('    };', start)
        block = deps_nix[start:end]
        ver_m = re.search(r'version\s*=\s*"([^"]+)"', block)
        sha_m = re.search(r'sha256\s*=\s*"([^"]+)"', block)
        if ver_m and sha_m:
            nix_deps[name] = (ver_m.group(1), sha_m.group(1))

    missing = set(mix_deps.keys()) - set(nix_deps.keys())
    if missing:
        print(f"{deps_path} is missing dependencies from {lock_path}: {', '.join(sorted(missing))}")
        status = 1

    mismatches = []
    for k, (m_ver, m_sha) in mix_deps.items():
        if k in nix_deps:
            n_ver, n_sha = nix_deps[k]
            if m_ver != n_ver or m_sha != n_sha:
                mismatches.append(f"{k} ({lock_path} {m_ver} vs {deps_path} {n_ver})")
    if mismatches:
        print(f"{deps_path} version/hash mismatch with {lock_path}: {', '.join(mismatches)}")
        status = 1

sys.exit(status)
PYEOF
)"; then
      fail "Nix dependency pins do not match manifests:
$(echo "$err" | sed 's/^/    /')
  Run ./scripts/regenerate-derived.sh for a deps.nix, or update default.nix to match mix.lock / assets/package.json."
    fi
  fi
fi

# --- Nix npm dependencies: lockfile matches the pinned hash -----------------
#
# Recomputes the hash and compares strings. Building `.#...npmDeps` instead
# proves nothing: see scripts/lib/npm-deps-hash.sh for why a cache hit passes
# it with a stale hash, which is how #967 merged green and broke master.
if command -v nix >/dev/null 2>&1; then
  # shellcheck source=scripts/lib/npm-deps-hash.sh
  source "$root/scripts/lib/npm-deps-hash.sh"
  for npm_target in "${npm_deps_targets[@]}"; do
    read -r npm_lockfile npm_binding <<<"$npm_target"
    npm_pinned="$(npm_deps_hash_pinned "$npm_binding")"
    if ! npm_computed="$(npm_deps_hash "$npm_lockfile")"; then
      fail "could not compute the $npm_binding hash of $npm_lockfile (see above)."
    elif [ "$npm_computed" != "$npm_pinned" ]; then
      fail "$npm_binding.hash in $npm_deps_nix_file is stale for $npm_lockfile:
    pinned:   $npm_pinned
    computed: $npm_computed
  Run ./scripts/update-npm-deps-hash.sh and commit the result."
    else
      echo "$npm_binding.hash matches $npm_lockfile ($npm_computed)."
    fi
  done
else
  echo "note: nix not on PATH, skipping the npmDeps.hash half of this check" >&2
fi

if [ "$status" -eq 0 ]; then
  echo "Generated artifacts agree with their manifests."
fi

exit "$status"
