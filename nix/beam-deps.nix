# Mix dependency sources and their native build inputs for nix/packages (the
# release, through mixRelease's mixNixDeps): the patched sources and the
# vendored crates.
{ pkgs, beamPackages }:

let
  # Fine package (needed for lazy_html). Keep in lockstep with mix.lock's
  # `fine` entry: lazy_html's C++ NIF build copies this source tree to
  # /build/fine-${fineVersion} so its Makefile can find fine.hpp there; a
  # stale version here silently breaks the sandbox build (the compiler
  # looks for /build/fine-<mix.lock version>/c_include/fine.hpp).
  fineVersion = "0.1.6";
  fineSrc = beamPackages.fetchHex {
    pkg = "fine";
    version = fineVersion;
    sha256 = "5638eb4495488e885ebec167fa57973e5c35e1a50c344eb7666c90ec1c4e3b12";
  };

  # Download crates from the CDN rather than the crates.io API host.
  #
  # crates.io enforces an identifying User-Agent on
  # `crates.io/api/v1/crates/<name>/<version>/download` and 403s the ones it
  # does not recognise. That is what broke `fetchCargoVendor`, and it caught
  # up with `importCargoLock`'s plain curl UA too: every `CI / Nix` run since
  # 2026-08-27 died on `cannot download crate-<name>.tar.gz from any mirror`,
  # on a different arbitrary crate each time.
  #
  # `static.crates.io` is the CDN behind the API and enforces no such policy.
  # nixpkgs made this the default in c0a89c379 (2026-05-27), which is newer
  # than the nixpkgs this flake pins, so the override is applied here. It can
  # go away when that pin moves past that commit.
  crateRegistries = {
    "https://github.com/rust-lang/crates.io-index" = "https://static.crates.io/crates";
  };

  # Heroicons (git dependency, not an Elixir package, so mix2nix skips it).
  heroicons = pkgs.fetchFromGitHub {
    owner = "tailwindlabs";
    repo = "heroicons";
    rev = "v2.2.0";
    hash = "sha256-Jcxr1fSbmXO9bZKeg39Z/zVN0YJp17TX3LH5Us4lsZU=";
  };

  # Lexbor (needed for lazy_html NIF compilation). Its Makefile would
  # otherwise `git clone` it into _build/c/third_party/lexbor/<rev>.
  lexborRev = "244b84956a6dc7eec293781d051354f351274c46";
  lexbor = pkgs.fetchFromGitHub {
    owner = "lexbor";
    repo = "lexbor";
    rev = lexborRev;
    hash = "sha256-Oup/lGU8a9Dqfho4Llg39t9Y9n4xfUmGk0772OkpnLQ=";
  };

  # Run from the lazy_html source root.
  lexborPrepare = ''
    mkdir -p _build/c/third_party/lexbor
    cp -r ${lexbor} _build/c/third_party/lexbor/${lexborRev}
    chmod -R u+w _build/c/third_party/lexbor
  '';

  # Import Mix dependencies from deps.nix with overrides for Nix sandbox builds
  mixNixDeps = import ../deps.nix {
    lib = pkgs.lib;
    beamPackages = beamPackages;
    overrides = final: prev: {
      # lazy_html: prefetch lexbor and configure fine.hpp
      lazy_html = prev.lazy_html.override {
        nativeBuildInputs = [ pkgs.cmake pkgs.gnumake pkgs.gcc ];
        dontUseCmakeConfigure = true;

        preConfigure = lexborPrepare + ''

          cp -r ${fineSrc} /build/fine-${fineVersion}
          chmod -R u+w /build/fine-${fineVersion}
        '';

        preBuild = ''
          export HOME=/tmp
          mkdir -p /tmp/.cache/elixir_make
        '';
      };

      # exqlite: needs HOME for elixir_make cache
      exqlite = prev.exqlite.override {
        buildInputs = [ pkgs.sqlite ];
        preBuild = ''
          export HOME=/tmp
          mkdir -p /tmp/.cache/elixir_make
        '';
      };

      # argon2_elixir: needs HOME for elixir_make cache
      argon2_elixir = prev.argon2_elixir.override {
        preBuild = ''
          export HOME=/tmp
          mkdir -p /tmp/.cache/elixir_make
        '';
      };

      # bcrypt_elixir: needs HOME for elixir_make cache
      bcrypt_elixir = prev.bcrypt_elixir.override {
        preBuild = ''
          export HOME=/tmp
          mkdir -p /tmp/.cache/elixir_make
        '';
      };

    };
  };
in
{
  inherit fineVersion fineSrc crateRegistries heroicons lexbor lexborPrepare mixNixDeps;
}
