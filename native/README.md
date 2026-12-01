# Native crates

## Every new NIF crate needs its own .cargo/config.toml

A crate under `native/` needs this file, or the Alpine images fail to build:

```toml
[target.'cfg(target_os = "macos")']
rustflags = ["-C", "link-arg=-undefined", "-C", "link-arg=dynamic_lookup"]

[target.'cfg(target_env = "musl")']
rustflags = ["-C", "target-feature=-crt-static"]
```

`native/mydia_subsync/.cargo/config.toml` is the reference copy. A NIF is a cdylib the BEAM dlopens, and on musl the default
`crt-static` feature forbids producing a cdylib at all, so `mix compile` dies
with:

```text
error: cannot produce cdylib for `<crate> v0.1.0` as the target
x86_64-unknown-linux-musl does not support these crate types
```

Hit on 2026-08-27. `native/mydia_subsync`, the subtitle re-sync NIF, shipped in
PR #588 without this file and broke the musl build on master. Fixed in #589 by
copying another crate's config verbatim.

The trap is that no pre-merge gate is musl. All of these passed on the broken
commit: the full Elixir suite locally and in CI, `cargo test`, `clippy` and `fmt`
for the crate including a CI job added in that same PR, and
the Nix package build (then the `package` check, now
`nix build .#packages.x86_64-linux.default`) run locally to completion, which
produced a working `.so`. Nix and devenv are glibc, so no pre-merge check
compiles a new crate for musl.

Copy the config into a new crate as part of the same commit that creates its
`Cargo.toml`. Do not rely on review or CI to catch its absence. The nix
`postConfigure` in `nix/packages/flake-module.nix` overwrites this file with
vendoring config, which is harmless because nix builds glibc, where neither block
applies.

## Rust rules

Every first-party crate (`native/`, `plugins/`, `plugins-extra/`) uses one
lint set: clippy pedantic, no `dbg!` or printing, no
`unsafe` outside generated code, no `unwrap`, `expect`, `panic!`, `todo!` or
`unimplemented!` in non-test code, and a `reason` on every lint exception.

- The canonical tables live in `rust-lints.toml`. Each `Cargo.toml` carries a
  copy, and `scripts/check-rust-lints.sh` (pre-commit and CI) fails when one drifts. A
  crate may add entries, never drop or weaken one.
- `clippy.toml` at the repo root relaxes the panic and print lints inside tests.
  It is the only clippy.toml allowed.
- An exception is local and states why:
  `#[expect(clippy::cast_possible_truncation, reason = "track index is < 64")]`.
  Prefer `#[expect]`, which errors once the lint stops firing, so stale
  exceptions surface. Use `#[allow]` only where `expect` cannot work, such as
  generated code.
- A genuine invariant may keep `expect("...")` under
  `#[expect(clippy::expect_used, reason = "...")]`. Anything a caller, the
  network or the filesystem can trigger returns an error instead.
- `clippy.toml` covers `#[test]` fns and `#[cfg(test)]` modules only. An
  integration-test crate (`tests/*.rs`, with the modules it includes) whose
  helpers sit outside `#[test]` fns takes one crate-level
  `#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic, reason = "...")]`.
  That allow is for test crates only, never for production code.
- Adding a crate: copy the tables from `rust-lints.toml` into its `Cargo.toml`.
  Crates under `native/`, `plugins/` and `plugins-extra/` are
  linted automatically by the pre-commit hooks. CI's checks for a new crate
  under `native/` need an entry in `nix/ci/rust.nix`'s
  crate list; the `ci-crate-list` check fails until it has one.

Each group has its own gate, all running clippy with `-D warnings`:

- `scripts/check-rust.sh` covers `native/*` with
  `--all-targets --all-features`.
- `scripts/check-plugins.sh` covers the plugins against `wasm32-wasip2`, test
  code included, and reports every failing crate instead of stopping at the first.
- In CI, `nix/ci/rust.nix` runs these same commands as flake checks.
- `scripts/test-plugins.sh` runs the plugin tests on the host, which clippy only
  type-checks.
