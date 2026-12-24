# The source file set the Nix package (default.nix)
# builds from, so its `src` is never `../..` and an edit outside these files
# (docs, tests, scripts) does not rebuild it.
{ lib, root }:

let
  fs = lib.fileset;
  at = path: root + "/${path}";
  # Tolerates paths absent from a dirty checkout (build output, empty dirs).
  maybe = path: fs.maybeMissing (at path);

  # The Elixir app without build output and lint configs.
  elixirApp = fs.difference
    (fs.unions [
      (at "mix.exs")
      (at "mix.lock")
      (at "config")
      (at "lib")
      (at "priv")
    ])
    (maybe "priv/static/assets");

  # package.json, the lock, js/, css/ and vendor/. node_modules is never
  # tracked, but a dirty checkout has one.
  assets = fs.difference (at "assets") (maybe "assets/node_modules");

  # The app and its assets.
  mydiaPackage = fs.unions [
    elixirApp
    assets
  ];
in
{
  inherit mydiaPackage;
  toSource = set: fs.toSource { inherit root; fileset = set; };
}
