# The source file set the Nix package (mkMydia in nix/packages/flake-module.nix)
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
      (fs.fileFilter (file: file.hasExt "wasm") (at "priv/plugins"))
    ]);

  # package.json, the lock, js/, css/ and vendor/. node_modules is never
  # tracked, but a dirty checkout has one.
  assets = fs.difference (at "assets") (maybe "assets/node_modules");

  # The subsync NIF crate.
  subsyncCrate = fs.unions [ (at "native/mydia_subsync") toolchainFiles ];

  # Plugin guests path-depend on the plugin SDK and its proc-macro crate.
  plugins = fs.unions [
    (at "plugins")
    (at "native/mydia_plugin_sdk")
    (at "native/mydia_plugin_macros")
    toolchainFiles
  ];

  # The app, its assets, the Rustler NIF `mix compile` builds
  # (lib/mydia/subsync.ex), the bundled plugin guests and their SDK (the
  # `:plugins` compiler), and the root .cargo/config.toml every crate build
  # walks up to.
  mydiaPackage = fs.unions [
    elixirApp
    assets
    subsyncCrate
    plugins
    (maybe ".cargo/config.toml")
  ];
in
{
  inherit mydiaPackage;
  toSource = set: fs.toSource { inherit root; fileset = set; };
}
