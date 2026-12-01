#!/usr/bin/env bash
# Asserts the BEAM pins hold. .elixir-version must be the only file naming an
# Elixir version, and .otp-version the only file naming an OTP major.
#
# Run by ci-nix.yml's "Check / BEAM Pin" job, and runnable locally. Needs only
# a git checkout, since it scans tracked files.
#
# Scope: every file that can select an SDK (nix modules, workflows, scripts,
# ./dev and mix.exs). Exclusions, each for a reason:
#   - mix.exs, for the Elixir scan only. Its `elixir:` requirement is a Hex
#     version floor used in dependency resolution, not an SDK selection, and
#     Mix cannot read that floor from an external file.
#   - `uses:` lines. SHA-pinning an action with a trailing version comment is
#     not an SDK selection and must not trip this check.
#   - NIF versions (`nif-N.N`), for the Elixir scan only. A precompiled NIF's
#     ABI version is not an Elixir version, and the wasmex checksum file that
#     names one is itself called checksum-Elixir.*. Only that token is
#     stripped, so an Elixir version elsewhere on the same line still counts.
#
# Both scans ignore case, so shouty spellings such as an ELIXIR_VERSION or
# ERLANG_VERSION env var are caught too.
#
# This script is in scope for its own scan, so do not write a version literal
# in these comments either.
set -euo pipefail

cd "$(dirname "$0")/.."

fail=0

# $1: grep -E pattern. $2: optional extra grep flag (-i).
scan() {
  git ls-files -z \
      '*.nix' '.github/workflows/*' 'scripts/*' 'dev' 'mix.exs' \
    | xargs -0 grep -HnI ${2:-} -E "$1" \
    | grep -vE ':[[:space:]]*uses:[[:space:]]*[^[:space:]]+@' \
    || true
}

elixir_hits="$(
  scan 'elixir' -i \
    | grep -vE '^mix\.exs:' \
    | grep -viE 'elixir_make|bcrypt_elixir|argon2_elixir|yaml_elixir' \
    | sed -E 's/nif-[0-9]+(\.[0-9]+)+//gI' \
    | grep -iE '[0-9]+\.[0-9]+|elixir_[0-9]' \
    || true
)"
if [ -n "$elixir_hits" ]; then
  echo "::error::An Elixir version literal escaped .elixir-version"
  echo "$elixir_hits"
  echo
  echo ".elixir-version is the single source of truth. Read from it instead:"
  echo "  nix         -> import ./beam-version.nix { inherit pkgs; }"
  fail=1
else
  echo "OK: .elixir-version is the only file naming an Elixir version."
fi

otp_pattern="erlang[_-][0-9]|otp-[0-9]|(otp|erlang)[-_]version[\"']?[[:space:]]*[:=][[:space:]]*[\"']?[0-9]|\\botp[[:space:]]*[0-9]{2}\\b"
otp_hits="$(scan "$otp_pattern" -i)"
if [ -n "$otp_hits" ]; then
  echo "::error::An OTP major escaped .otp-version"
  echo "$otp_hits"
  echo
  echo ".otp-version is the single source of truth. Read from it instead:"
  echo "  nix         -> import ./beam-version.nix { inherit pkgs; }"
  fail=1
else
  echo "OK: .otp-version is the only file naming an OTP major."
fi

exit "$fail"
