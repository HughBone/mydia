# The Mydia release (SQLite), built from this checkout with the caller's nixpkgs:
#   nix-build
#
# `previous` is an earlier build's `cache` output. With it, only the modules
# that changed since are compiled.
{ pkgs ? import <nixpkgs> { }, previous ? null }:

let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;

  # Elixir/OTP pinned by .elixir-version and .otp-version. Overriding
  # `elixir` makes mixRelease and every dep in deps.nix compile on it.
  beamPin = import ./beam-version.nix { inherit pkgs; };
  beamPackages = beamPin.beam.overrideScope (_final: _prev: {
    elixir = beamPin.elixir;
  });

  # Mix dependencies from deps.nix with their sandbox overrides
  # (exqlite, argon2/bcrypt) and heroicons. Defined in nix/beam-deps.nix.
  inherit (import ./nix/beam-deps.nix { inherit pkgs beamPackages; })
    mixNixDeps heroicons;

  # Source file sets; the release takes its src from mydiaPackage.
  ciSources = import ./nix/sources.nix { inherit lib; root = ./.; };

  # The subtitle re-sync NIF, built apart from the app so an Elixir change
  # does not recompile it.
  subsyncNif = pkgs.rustPlatform.buildRustPackage {
    pname = "mydia-subsync";
    version = "0.1.0";
    src = ciSources.toSource ciSources.subsyncCrate;
    sourceRoot = "source/native/mydia_subsync";
    # cargoLock hashes come from Cargo.lock, so there is no vendor hash to maintain.
    cargoLock.lockFile = ./native/mydia_subsync/Cargo.lock;
    # The crate's tests need a BEAM.
    doCheck = false;
  };

  # Platform-specific binary names for esbuild/tailwind.
  #
  # Throws rather than falling back. The previous `or "linux-x64"` was
  # silently wrong on any unlisted system, in three separate ways: it named
  # the Tailwind fetchurl (collapsing its version-qualified name back onto
  # the x86_64 one, defeating the stale-hash guard below), and it named the
  # _build/esbuild-* and _build/tailwind-* symlinks that the Elixir esbuild
  # and tailwind wrappers look for. A mismatched symlink makes those
  # wrappers try to download the binary at build time, which fails in the
  # sandbox for reasons that point nowhere near this table.
  platformSuffix = {
    "x86_64-linux" = "linux-x64";
    "aarch64-linux" = "linux-arm64";
    "x86_64-darwin" = "darwin-x64";
    "aarch64-darwin" = "darwin-arm64";
  }.${system} or (throw
    "mydia: no esbuild/tailwind platform suffix recorded for ${system}; add one to platformSuffix in default.nix (tailwindBinaries below needs an entry too)");

  # Pre-fetch npm dependencies (required for sandbox build)
  npmDeps = pkgs.fetchNpmDeps {
    src = ./assets;
    hash = "sha256-sTMFJbEqzoWwdCtr3Wd0V2YLUgH2F/iI1EODJZedoBI=";
  };

  # Tailwind CSS v4 standalone binary. nixpkgs does ship tailwindcss_4, but
  # at 4.2.0, behind the 4.3.3 pinned in lockstep across config, nix and npm
  # (344719f8), so the release binary is fetched directly instead.
  tailwindVersion = "4.3.3";

  # Keep in sync with tailwindVersion. These are content hashes, so every
  # entry can be computed from any machine regardless of its own platform:
  #   nix store prefetch-file \
  #     https://github.com/tailwindlabs/tailwindcss/releases/download/v<version>/<binary>
  tailwindBinaries = {
    "x86_64-linux" = {
      name = "tailwindcss-linux-x64";
      hash = "sha256-3GGzrGuMnKh0wMxMV7JAl5GmTFVAQEyl9TZzYLq8MTo=";
    };
    "aarch64-linux" = {
      name = "tailwindcss-linux-arm64";
      hash = "sha256-Vf0LJBIU7/PeHo7k8ieWZi8tLnpJvPynR3z9C6w5gZU=";
    };
    "x86_64-darwin" = {
      name = "tailwindcss-macos-x64";
      hash = "sha256-eSLglT8hEMBZduO/WPFOZD2QQnV152a31DP1+Ay+5+E=";
    };
    "aarch64-darwin" = {
      name = "tailwindcss-macos-arm64";
      hash = "sha256-zfZGcCmHp0NGTf9NnGD9RIDRwec92Bmppn8QeIFdzp0=";
    };
  };

  # Fail loudly on an unrecognised system. The previous fallback handed out
  # an all-A placeholder hash, which surfaced as an opaque hash mismatch
  # rather than "this platform was never set up".
  tailwindBinary = tailwindBinaries.${system} or (throw
    "mydia: no Tailwind ${tailwindVersion} binary recorded for ${system}; add one to tailwindBinaries in default.nix (platformSuffix above needs an entry too)");

  tailwindcss_4_src = pkgs.fetchurl {
    # Version-qualified on purpose. Fixed-output derivations are keyed by
    # (hash, name) and ignore the URL entirely, so a stale hash can be
    # satisfied by whatever is already in the local store under the same
    # name. That is exactly what happened when 344719f8 bumped the version
    # without updating the hash: the 4.1.18 artifact already present
    # matched, the package built 4.1.18 while claiming 4.3.3, and it only
    # failed on machines with a cold store. Including the version in the
    # name makes a stale hash force a real fetch, and fail immediately.
    name = "tailwindcss-${tailwindVersion}-${platformSuffix}";
    url = "https://github.com/tailwindlabs/tailwindcss/releases/download/v${tailwindVersion}/${tailwindBinary.name}";
    hash = tailwindBinary.hash;
  };
  # Patch the binary for NixOS (fix interpreter and library paths)
  tailwindcss_4 = pkgs.stdenv.mkDerivation {
    pname = "tailwindcss";
    version = tailwindVersion;
    src = tailwindcss_4_src;
    dontUnpack = true;
    # Tailwind v4's standalone binary is a bun single-file executable: the Bun
    # runtime with the JS payload appended past the ELF sections. stdenv's
    # default fixupPhase strip discards that payload, leaving a binary that
    # runs as bare Bun and silently emits an EMPTY stylesheet — the package
    # builds fine and the app boots with no CSS at all. Never strip it.
    dontStrip = true;
    # autoPatchelfHook and the libstdc++ wrapping below are ELF-only. The
    # macOS builds are self-contained Mach-O binaries and need neither.
    nativeBuildInputs = [ pkgs.makeWrapper ]
      ++ pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.autoPatchelfHook;
    buildInputs =
      pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.stdenv.cc.cc.lib;
    installPhase = ''
      mkdir -p $out/bin
      cp $src $out/bin/tailwindcss
      chmod +x $out/bin/tailwindcss
    '';
    # bun unpacks the bundled @parcel/watcher native addon to /$bunfs/root/
    # at RUNTIME, so autoPatchelfHook cannot reach it — it does not exist at
    # build time. Without libstdc++ on the loader path the addon fails with
    # ERR_DLOPEN_FAILED. Wrap rather than patch.
    postFixup = pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
      wrapProgram $out/bin/tailwindcss \
        --prefix LD_LIBRARY_PATH : ${pkgs.stdenv.cc.cc.lib}/lib
    '';
    # Assert the packaged binary really is the pinned version. Combined with
    # the version-qualified src name, this makes a hash/version mismatch a
    # build failure rather than a silently wrong Tailwind, and it also
    # re-checks that the payload survived fixup (see dontStrip above): a
    # stripped binary runs as bare Bun and prints no Tailwind version.
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      if ! $out/bin/tailwindcss --help 2>&1 | grep -q "v${tailwindVersion}"; then
        echo "ERROR: packaged Tailwind does not report v${tailwindVersion}:" >&2
        $out/bin/tailwindcss --help 2>&1 | head -2 >&2
        exit 1
      fi
      runHook postInstallCheck
    '';
  };

  # A cache is only reused when everything but lib/ and priv/ is the same; Mix
  # itself tracks those two by digest.
  cacheKey = builtins.hashString "sha256" (toString [
    beamPackages.elixir
    (lib.attrValues mixNixDeps)
    subsyncNif
    (lib.fileset.toSource { root = ./.; fileset = lib.fileset.unions [ ./mix.exs ./mix.lock ./config ]; })
  ]);

  # Extract default version from mix.exs version() function
  version = let
    content = builtins.readFile ./mix.exs;
    singleLine = builtins.replaceStrings ["\n"] [" "] content;
    # Match the fallback: nil -> "0.0.0-dev"
    matched = builtins.match ''.*nil -> "([0-9]+[.][0-9]+[.][0-9]+[^"]*)".*'' singleLine;
  in if matched != null then builtins.head matched else "0.0.0-dev";

in
beamPackages.mixRelease {
  pname = "mydia";
  inherit version;
  outputs = [ "out" "cache" ];
  # A file set of exactly what the build reads (sources.nix
  # `mydiaPackage`), not the whole repository: with `./.` every
  # tracked edit, docs included, changed the package's hash and
  # rebuilt it, and with it every VM test that boots it.
  src = ciSources.toSource ciSources.mydiaPackage;

  mixNixDeps = mixNixDeps;

  nativeBuildInputs = [
    pkgs.nodejs
    pkgs.git
    pkgs.npmHooks.npmConfigHook
  ];

  # Runtime dependencies for NIFs
  buildInputs = [
    pkgs.sqlite
    pkgs.ffmpeg_6-headless
  ];

  # Don't strip symbols (needed for Erlang NIFs)
  dontStrip = true;

  # Environment variables for build and release phases. Under nixpkgs
  # structuredAttrs, variables must be declared in `env` rather than as
  # top-level derivation attributes.
  env = {
    HOME = "/tmp";
    MYDIA_PREBUILT_NIFS = "1";
  };

  # Remove dev/test dependencies from the build
  removeCookie = false;

  # Pre-fetched npm dependencies
  inherit npmDeps;
  npmRoot = "assets";

  # Configure asset compilation
  preBuild = ''
    # Create deps symlinks for packages linked in _build/prod/lib but
    # missing from deps/ (e.g. buildRebar3 packages like hackney, luerl).
    # This runs here rather than in postConfigure: nixpkgs links the
    # mixNixDeps sources into deps/ from a postConfigure hook, and the
    # postConfigure attribute runs before those hooks, when deps/ does
    # not exist yet.
    mkdir -p deps
    for lib_dir in _build/prod/lib/*; do
      dep_name=$(basename "$lib_dir")
      if [ ! -e "deps/$dep_name" ]; then
        # Link the full app directory (not just /src) so Mix finds .app files
        ln -s "$(readlink -f "$lib_dir")" "deps/$dep_name"
      fi
    done
    echo "deps/ holds $(ls deps/ | wc -l) entries"

    # Copy heroicons to deps (git dependency, not handled by mixNixDeps)
    mkdir -p deps/heroicons
    cp -r ${heroicons}/optimized deps/heroicons/

    mkdir -p priv/native
    cp ${subsyncNif}/lib/libmydia_subsync.so priv/native/mydia_subsync.so

    # Link platform-specific binaries for esbuild and tailwind
    # Use tailwindcss v4 binary (patched for NixOS)
    # The tailwind mix installer (>= 0.5) embeds the configured
    # version in the expected binary path (tailwind-<target>-<version>),
    # so the symlink name must include it or install_and_run/2 thinks
    # the binary is missing and tries to fetch it over the network,
    # which fails in the sandboxed build.
    mkdir -p _build
    ln -sf ${pkgs.esbuild}/bin/esbuild _build/esbuild-${platformSuffix}
    ln -sf ${tailwindcss_4}/bin/tailwindcss _build/tailwind-${platformSuffix}-${tailwindVersion}

    # Build assets (use --no-deps-check to skip lock verification for Nix-managed deps)
    export MIX_ENV=prod
    ${lib.optionalString (previous != null) ''
      if [ "$(cat ${previous}/key)" = ${cacheKey} ]; then
        echo "reusing the previous build's modules"
        cp -r --no-preserve=mode ${previous}/mydia _build/prod/lib/
        cp -r --no-preserve=mode ${previous}/phoenix-colocated _build/prod/
        # Store files all share one mtime. Newer sources make Mix compare digests.
        find _build/prod/lib/mydia -exec touch -h -d '1 hour ago' {} +
        find lib priv -type f -exec touch {} +
      fi
    ''}
    mix do compile --no-deps-check, assets.deploy
  '';

  postBuild = ''
    mkdir $cache
    cp -r _build/prod/lib/mydia _build/prod/phoenix-colocated $cache/
    rm -rf $cache/mydia/priv
    echo ${cacheKey} > $cache/key
  '';

  # MIX_ENV is set by mixRelease automatically

  # Post-install: wrap the release binary to include runtime deps
  postInstall = ''
    wrapProgram $out/bin/mydia \
      --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.ffmpeg_6-headless pkgs.sqlite pkgs.openssl ]}
  '';

  # Boot the release once. `bin/mydia eval` runs the config providers
  # and Config.Provider.boot/2's compile_env validation, which is
  # exactly what aborted the v0.14.0-beta.4 NixOS module, without
  # starting an application, opening a database, or touching the
  # network. Without this the same failure only appears in the
  # push-only VM test, as a 900 second timeout on wait_for_unit with
  # the real error buried in the guest's journal.
  #
  # config/runtime.exs requires these three under SQLite.
  # Mydia.Release.Env.fetch_secret!/2 enforces a 32 character floor, so
  # these are long enough to pass and are obvious throwaways; they
  # never leave the sandbox and never reach the output. RELEASE_TMP has
  # to be redirected because it defaults to a directory inside the
  # release root, which is the read-only store path.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    export RELEASE_TMP=$(mktemp -d)
    export RELEASE_DISTRIBUTION=none
    export SECRET_KEY_BASE=nix-install-check-not-a-real-secret-key-base-value
    export GUARDIAN_SECRET_KEY=nix-install-check-not-a-real-guardian-secret-key
    export DATABASE_PATH=$RELEASE_TMP/install-check.db
    export MYDIA_DATA_DIR=$RELEASE_TMP

    echo "install check: booting the release to validate its configuration"
    $out/bin/mydia eval '
      expected = Ecto.Adapters.SQLite3
      actual = Application.fetch_env!(:mydia, :database_adapter)
      if actual != expected do
        IO.puts(:stderr, "FATAL: expected database adapter #{inspect(expected)}, got #{inspect(actual)}")
        System.halt(1)
      end
    '

    runHook postInstallCheck
  '';
}
