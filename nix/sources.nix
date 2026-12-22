# The source file set the Nix package (default.nix)
# builds from, so its `src` is never `../..` and an edit outside these files
# (docs, tests, scripts) does not rebuild it.
{ lib, root }:

let
  fs = lib.fileset;
  at = path: root + "/${path}";
  # Tolerates paths absent from a dirty checkout (build output, empty dirs).
  maybe = path: fs.maybeMissing (at path);

  # clippy.toml is read by clippy for every crate (it walks up from the
  # manifest), so a crate's set needs it.
  toolchainFiles = fs.unions [
    (at "rust-toolchain.toml")
    (at "rust-lints.toml")
    (at "clippy.toml")
  ];

  # The Elixir app without build output and lint configs.
  elixirApp = fs.difference
    (fs.unions [
      (at "mix.exs")
      (at "mix.lock")
      (at "config")
      (at "lib")
      (at "priv")
    ])
    (fs.unions [
      (maybe "priv/native")
      (maybe "priv/static/assets")
    ]);

  # package.json, the lock, js/, css/ and vendor/. node_modules is never
  # tracked, but a dirty checkout has one.
  assets = fs.difference (at "assets") (maybe "assets/node_modules");

  # The subsync NIF crate.
  subsyncCrate = fs.unions [
    (fs.difference (at "native/mydia_subsync") (maybe "native/mydia_subsync/target"))
    toolchainFiles
    (maybe ".cargo/config.toml")
  ];

  # The app and its assets. The NIF is built separately from subsyncCrate.
  mydiaPackage = fs.unions [
    elixirApp
    assets
  ];
in
{
  inherit mydiaPackage subsyncCrate;
  toSource = set: fs.toSource { inherit root; fileset = set; };
}
