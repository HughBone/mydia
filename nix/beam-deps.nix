# Mix dependency sources and their native build inputs for default.nix (the
# release, through mixRelease's mixNixDeps): the patched sources.
{ pkgs, beamPackages }:

let
  inherit (pkgs) lib;

  # Heroicons (git dependency, not an Elixir package, so mix2nix skips it).
  heroicons = pkgs.fetchFromGitHub {
    owner = "tailwindlabs";
    repo = "heroicons";
    rev = "v2.2.0";
    hash = "sha256-Jcxr1fSbmXO9bZKeg39Z/zVN0YJp17TX3LH5Us4lsZU=";
  };

  # Import Mix dependencies from deps.nix with overrides for Nix sandbox builds
  allDeps = import ../deps.nix {
    inherit lib;
    beamPackages = beamPackages;
    overrides = final: prev: {
      # lazy_html is only for LiveView's test helpers, and slow to compile.
      phoenix_live_view = prev.phoenix_live_view.override {
        beamDeps = lib.remove prev.lazy_html prev.phoenix_live_view.beamDeps;
      };

      # exqlite: links nixpkgs' SQLite, since compiling the bundled one holds up
      # every build that follows. Needs HOME for elixir_make cache.
      exqlite = prev.exqlite.override {
        buildInputs = [ pkgs.sqlite ];
        env.EXQLITE_USE_SYSTEM = "1";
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
  # Dev and test only in mix.exs, with what only they need.
  mixNixDeps = removeAttrs allDeps [
    "bunt"
    "bypass"
    "credo"
    "dialyxir"
    "erlex"
    "ex_machina"
    "file_system"
    "fine"
    "httpoison"
    "lazy_html"
    "libgraph"
    "mix_unused"
    "phoenix_live_reload"
    "tesla"
    "wallaby"
    "web_driver_client"
  ];
in
{
  inherit heroicons mixNixDeps;
}
