# Toolchains for the Nix package (nix/packages).
{ inputs, pkgs, system }:

let
  # BEAM packages (Erlang/Elixir). The OTP major and the Elixir minor come
  # from .otp-version and .elixir-version through beam-version.nix, the
  # same files scripts/setup-dev.sh reads.
  # Overriding `elixir` in the set makes mixRelease and every buildMix dep
  # in deps.nix compile on it, rather than on whatever patch nixpkgs
  # happens to default this set to.
  #
  # `overrideScope`, not `.extend`: this nixpkgs pin has already removed
  # `.extend` from beamPackages in favor of `.overrideScope` (it throws
  # "'beamPackages.extend' has been replaced by 'beamPackages.overrideScope'"
  # when evaluated, even though `? extend` reports the attribute present).
  beamPin = import ../beam-version.nix { inherit pkgs; };
  beamPackages = beamPin.beam.overrideScope (_final: _prev: {
    elixir = beamPin.elixir;
  });

  # Pinned Rust toolchain (rust-overlay, same construction as the dev
  # shells, pinned by flake.lock), which the release build uses for the
  # subsync NIF.
  rustPkgs = import inputs.nixpkgs {
    inherit system;
    overlays = [ inputs.rust-overlay.overlays.default ];
  };
  rustToolchain = rustPkgs.rust-bin.stable.latest.minimal;

in
{ inherit beamPin beamPackages rustToolchain; }
