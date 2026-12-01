# CI mechanics

How the workflows in this directory actually behave, including the parts that let
breakage sit unnoticed. For the catalogue of known flakes and how to read a red
check, see `ci-flakes.md` next to this file.

This file is deliberately **not** called `README.md`. GitHub picks the repository
landing page from `.github/README.md` before the root `README.md`, so a README
here silently replaces the project's front page with this document. It did, from
46cbdfdb0 until it was noticed. Any new doc in this directory needs a name other
than `README.md`.

## The NixOS module tests skip human PRs and block nothing

`nixos-module` and `nixos-module-postgres` (`nix/checks/flake-module.nix`) boot
the package in a QEMU VM. They are flake checks, no longer gated on
`flake.lock`, and they build `packages.default` and `packages.postgres` as
inputs (`ciInternal.package-default`, `ciInternal.package-postgres`), which
is why there is no separate `Build / Packages` job.

`scripts/ci-plan.sh` lists them apart from the other checks, and ci.yml
builds them in their own matrix job, `Nix / NixOS (<name>)`, which
`Nix / Checks` does not include, so they are not part of `Test` or
`Test / PostgreSQL`. A QEMU boot on a shared runner is the slowest and
flakiest build in the set, and gating every merge on them would make a VM
hiccup a merge blocker.

They also skip most pull requests. When this was decided the packages took
`src = ../..`, so a docs-only or translation-only PR rebuilt both, about 28
runner-minutes and 16 minutes of wall clock per PR, for a result nobody had
to read. The packages now take the `mydiaPackage` file set
(`nix/ci/sources.nix`: the Elixir app, assets, the NIF and plugin crates), so an edit outside it leaves them, and these
tests, cached; the PR policy has not been revisited since. The job runs on
main pushes, on manual dispatches, and on
pull requests opened by Dependabot (if Dependabot is enabled); main pins
include its outputs. On any other PR the `Nix / Plan` summary still lists the NixOS tests
the cache lacks, marked as not built, and no `Nix / NixOS` job appears.
When both are already in the cache (a passed result for exactly this
input), the planner leaves the matrix empty and the job is skipped.

So a red `Nix / NixOS` on main is a real signal nobody is forced to read.
For any `.nix`, `flake.lock` or packaging change, get the result before
merging: build the affected checks locally
(`nix build .#checks.x86_64-linux.<name> -L`), or dispatch CI on the branch
(`gh workflow run ci.yml --ref <branch>`), which runs the NixOS jobs and
pushes their outputs, so main's own run then finds them cached.

## npmDeps.hash must move with package-lock.json

`npmDeps.hash` in `nix/packages/flake-module.nix` is a fixed-output derivation
hash and must be bumped in the same commit as any `assets/package-lock.json`
change. The lockfile/binding pairs are listed once, in `npm_deps_targets` in `scripts/lib/npm-deps-hash.sh`. A stale
value fails the Nix build as
`error: hash mismatch in fixed-output derivation '...npm-deps.drv'`, with the
correct value on the `got:` line.

Two things keep it in step:

- The devenv pre-commit hook `npm-deps-hash` runs
  `scripts/update-npm-deps-hash.sh` whenever the lockfile is staged. It
  rewrites the hash and stops the commit; stage `flake-module.nix` and commit
  again. `scripts/regenerate-derived.sh` rewrites it (and the other derived
  files) after a dependency bump.
- `Check / Generated Freshness` recomputes the hash on every pull request and
  fails with the pinned and computed values side by side.

Both compute the hash with `prefetch-npm-deps` from the flake's pinned nixpkgs
(`scripts/lib/npm-deps-hash.sh`) and compare strings. Never gate this by
building `.#packages.x86_64-linux.default.npmDeps`. A fixed-output derivation's
store path depends only on its declared hash, so an unbumped hash names the path
main already built, the binary cache substitutes it, nothing is fetched, and
the build passes. An old CI check ran exactly that step. It passed on #967,
which changed the lockfile and left the hash, and main's `CI / Nix` went red
on the merge. The hash had drifted twice before (`d1109d65c`, `f00681d22`, 15
red main runs, fixed in #584), both times while the NixOS module tests still
ran on main pushes only.

The package now builds in ci.yml's NixOS module jobs, so a stale hash that gets
past the freshness check shows as a red `Nix / NixOS (<name>)` (the package
builds inside that job; the blocking `Nix / Input` wave never builds what only
the NixOS tests need). Those jobs block nothing and skip human pull requests
(see "The NixOS module tests skip human PRs and block nothing"), so on those
the freshness check is the only pre-merge guard: after a `package-lock.json`
change, dispatch CI on the branch or build `.#packages.x86_64-linux.default`
locally before merging. When one is red, grep its log for `hash mismatch` first. It is a one-line fix
(`./scripts/update-npm-deps-hash.sh`) and it masks everything downstream,
since the build aborts before the Rust crate vendoring even starts.

## The Elixir and OTP pins each live in one file

`.elixir-version` holds the Elixir minor and `.otp-version` the OTP major, and
nothing else may name either. `beam-version.nix` resolves the pair from one
nixpkgs beam set and throws when the pinned nixpkgs lacks the OTP set or the
Elixir attribute under it. `devenv.nix` imports that resolver and is the
toolchain for local development. `nix/toolchains.nix` imports it too, for the release build in
`nix/packages/flake-module.nix`, the NixOS module VM tests and every flake
check under `nix/ci/`.

This replaced a comment in `devenv.nix` asking three files to be kept in sync
by hand. That comment omitted `nix/packages/flake-module.nix`, which floated
to whatever `beam.packages.erlang_28` defaulted to and drifted onto Elixir
1.18.4 while `devenv.nix`/CI held 1.19.5. The
visible symptom was the `Test / NixOS Module (SQLite)` and `(PostgreSQL)`
jobs going red on main with every other job green, unnoticed pre-merge
because at the time neither ran on pull requests.

The OTP major had the same problem in a different shape: it was written by
hand as a nixpkgs attribute name in `devenv.nix` (twice), the Elixir resolver
and `nix/packages/flake-module.nix`, and nothing checked that they agreed.
Bumping it now means editing `.otp-version` only.

The Rust pin has the same shape and one more consumer, since the wasip2 plugin
guests' WASI version tracks it. See `plugins/README.md`.

## Quality gates

PR #186 (merged 2026-06-05) removed dead-code and duplicate-code grandfathering.

Credo is a true hard gate. CI runs `mix credo --strict`, every check is either
enabled and gating at zero or set to `false` with a rationale, and there is no
`exit_status: 0` anywhere, enforced by a grep guard in the `elixir-lint` flake
check (`nix/ci/elixir.nix`). The policy is documented in `CONTRIBUTING.md`.
`StructBracketAccess` was retired, since the type checker owns struct-access
safety, and `Refactor.Apply` is `false` because its only sites are intentional
`apply/3` behaviour dispatch in `library_item.ex` that the type checker rejects as
direct calls.

mix_unused is advisory by design and must not be promoted to blocking. A Phoenix
app's export analysis has irreducible false positives: controller actions via
router `apply` dispatch, HEEx function components, behaviour callbacks, and
default-argument arity artifacts, where for instance `count_books/1` is the
opts-arity of a live `count_books/0` and cannot be deleted. Ignores are
rule-shaped, as regexes or predicates, in `mix.exs`'s `unused_ignore/0`, including
a behaviour-callback predicate `MydiaQuality.behaviour_callback?/1`.

Four gotchas around it:

- The mix_unused `:unused` compiler must be prepended (`[:unused | base]`).
  Appending (`base ++ [:unused]`) produces no report in this version. It is gated
  to `Mix.env() in [:dev, :test]` and `UNUSED_CHECK=true`.
- The report runs on main pushes only, not on pull requests. It recompiles all
  765 files a second time and cost 199s of every run, measured 2026-09-03, for
  output nothing is gated on. It is the last step of ci.yml's `Lint / Ratchet`
  job, behind `if: github.event_name == 'push'`, and its failure is ignored.
  Run it yourself with `UNUSED_CHECK=true ./dev mix compile --force`.
- Build-time helper modules referenced by `mix.exs` are inlined in `mix.exs`
  rather than kept in a separate root file, so that `mix.exs` stays
  self-contained for builds that copy only `mix.exs` and `mix.lock`.
- The `mix compile --warnings-as-errors` gate runs in CI's test-env compile, so
  test-only warnings such as a duplicate `@doc` in `test/support/` fail CI even
  when a local dev-env compile is clean. Reproduce with
  `MIX_ENV=test mix compile --warnings-as-errors --force`.

### Dialyzer

The `dialyzer` flake check runs `mix dialyzer --format github` in
`MIX_ENV=test` on top of the SQLite test build and fails on any finding. The
PLTs are their own derivation, `ciInternal.dialyzer-plt`, built from the
compiled dependencies and the toolchain but not from `lib/`: an app edit
reuses the cached PLT, and a `mix.lock`, `patches/` or BEAM pin change
rebuilds it. A patch change therefore never meets a PLT built from other patch
content, which the old version-keyed Actions cache had to arrange by hand
(dialyxir compares dependency versions, not beam contents).
The `elixir-lint` check greps `mix.exs` for `ignore_warnings`, `lib/` and
`test/support/` for `@dialyzer`, and checks for a `.dialyzer_ignore.exs` file
(Dialyxir loads it by default without any `mix.exs` setting). It fails if any
of the three appears. The policy is in `CONTRIBUTING.md`.

### Rust lint and test-warning gates

Every crate under `native/` has three flake checks, `rust-<crate>-fmt`,
`-clippy` and `-test`, with the commands and flags `scripts/check-rust.sh` and
the old per-crate `cargo test` steps used; `rust-plugins` runs
`scripts/check-plugins.sh` and `scripts/test-plugins.sh` (`nix/ci/rust.nix`). `scripts/check-rust.sh` finds crates by
glob, so the `native-rust` pre-commit hook gates a new crate at once; the
checks need an entry in `nix/ci/rust.nix`'s crate list, and the
`ci-crate-list` check fails until the two agree.

The SQLite and PostgreSQL shards run `mix test --warnings-as-errors`, which
aborts the run after the tests finish when a test file emitted a compile warning. LiveViewTest
warnings raise through `config :phoenix_live_view, :test_warnings, :raise` in
`config/test.exs`, so they fail the individual test instead.

### Watching test-suite speed

The regression signal is already free on every run: ExUnit's
`Finished in Xs (Ys async, Zs sync)` line. Sync time is the number that matters
here, because `test/test_helper.exs` pins `max_cases: 1` on SQLite and
`Mydia.DataCase` forces database tests to `async: false`, so the suite is
overwhelmingly serial and a slowdown shows up as sync time climbing. Measured on
main 2026-09-03: `876.4 seconds (59.1s async, 817.3s sync)`. Since the suite
is sharded (below), each shard prints its own line, so compare a shard against
the same shard rather than against that whole-suite figure.

To find *which* tests are slow, profile on demand rather than in CI:

```bash
devenv shell -- bash -c 'MIX_ENV=test mix test --slowest-modules 20'
```

Do not add `--slowest` or `--slowest-modules` to the CI invocations. Both
automatically set `--trace`, and `--trace` forces `--max-cases 1` and sets the
test timeout to `:infinity` (`mix help test`; ExUnit's `max_cases/1` checks
`opts[:trace]` before any explicit `--max-cases`). On the PostgreSQL job that
silently serializes the whole suite, and on both jobs it means a hung test runs
until the GitHub job timeout instead of failing fast.

## ci.yml: the flake-check graph

The backend's checks are flake checks under `nix/ci/`: Elixir format, lint
and Dialyzer, the SQLite and PostgreSQL shards, the Wallaby browser suite
(`e2e-browser`), every Rust crate's fmt, clippy and tests, the plugins, the NixOS module VM tests and the repository guards. Each is a
derivation whose hash covers exactly the
files and toolchain it reads (every `src` is a `lib.fileset`), and every
built output goes to the niks3 binary cache, `cache.mydia.dev`. A run builds
what changed and substitutes the rest, so there is no path filter and no
Actions cache in `ci.yml`: the derivation graph is the filter. The graph,
with what each derivation reads, is in `nix/ci/README.md`, "The derivation
graph". In short: a `lib/` edit rebuilds the two test builds and everything
on top of them and leaves the dependency builds, the PLT, the NIFs and the
Rust checks cached; a `test/` edit reruns only the shards; a
workflow edit reruns only `ci-workflow-triggers`. A
Weblate `.po`-only PR
rebuilds the test build and runs every shard, because Gettext compiles the
catalogs into the backend; the old `Translations` fast path is gone.

The jobs, in order:

- `Nix / Plan` runs `scripts/ci-plan.sh`: `nix-eval-jobs
  --check-cache-status` over `checks.x86_64-linux`, which lists the checks
  the cache lacks, and the `ciInternal` derivations (compiled deps, test
  builds, NIFs, the PLT) that two or more of them still need.
- `Nix / Input (<name>)` builds each of those shared inputs once and pushes
  it, so the check jobs substitute it instead of each building its own copy.
  It is skipped for fork PRs, which cannot push, and for Dependabot runs,
  which may not get an OIDC token: inputs built where a push may fail only
  duplicate what each check job then builds for itself.
- `Nix / <check>` is one job per uncached check: `scripts/ci-nix-build.sh`,
  then a push of the output.
- `Nix / NixOS (<name>)` builds the uncached NixOS module VM tests the same
  way, outside the verdict, on main pushes, manual dispatches and
  Dependabot PRs only (see "The NixOS module tests skip human PRs and block
  nothing").
- `Nix / Checks` aggregates plan, inputs and checks: success when the plan
  succeeded and each of the two build jobs succeeded or was skipped (an
  empty matrix).
- `Nix / Pins` runs on main only and pins every check and `ciInternal`
  output as `main-<name>` (below). It never fails the run.

### Reading the plan

The `Plan` step's summary, "Nix plan", says how many inputs and checks this
run builds and lists them with their group (`sqlite`, `postgres`, `lint`,
`rust`, `nixos`, `other`); everything else was already
cached. The step log prints the same as JSON. A check missing from the matrix
passed on an earlier run with identical inputs, and its log is in the cache:
`nix build .#checks.x86_64-linux.<name>` substitutes the output and
`result/test.log` (shards, Rust tests) or `result/log` (the other
Elixir checks) is the run that cached it. An evaluation error fails the plan
with an `::error::` naming the attribute.

### Reproducing a check locally

    nix build .#checks.x86_64-linux.<name> -L

builds exactly what CI builds, in the same sandbox. With `cache.mydia.dev`
as a substituter (key
`cache.mydia.dev-1:5zkoQR4Gcrx1EEQ1GvHRPQ7EoHm8gNrrVoeAqX3ioFg=`) the inputs
come from the cache; devenv's shell does not set it, so pass
`--option extra-substituters https://cache.mydia.dev --option
extra-trusted-public-keys <key>` or add both to `nix.conf`. `nix log` on a
failed derivation shows its output again. New files must be visible to git
(`git add -N`) before Nix sees them. What the sandbox means for tests is in
`test/README.md`, "Sandboxed CI runs": no network, `--seed 0`, only the files
and tools the check lists. Four tests that need a real network interface or
a default route are tagged `:external` there and no longer run in CI
(`DirectUrlsTest` "includes local URLs", two `DirectUrlRefresherTest` cases
and a `Plugins.Net.GateTest` connect timeout); run them with
`./dev mix test --include external <file>`.

### niks3

CI pushes through niks3 at `niks3.mydia.dev` with a GitHub OIDC token, so
only `Nix / Input`, `Nix / <check>`, `Nix / NixOS` and `Nix / Pins` hold
`id-token: write`. A push that fails three times warns and never fails the
job (`.github/actions/nix-ci/push.sh`). PR runs push without a pin, and
`Nix / Pins` refreshes the `main-<name>` pins on every main run.

The cache server itself is not part of this repository (its Kubernetes
deployment was removed with `infra/`). If `niks3.mydia.dev` is unreachable or
does not accept this repository's OIDC tokens, pushes only warn and every
check builds from scratch; point `NIKS3_URL` and the substituter in
`.github/actions/nix-ci/action.yml` at your own cache, or drop them.

### Jobs outside the sandbox

- `Guards` runs the one guard that reads the workflows with `yq` (below).
  The file-only guards (Rust toolchain pin, Rust lint tables,
  pre-migration backup task, devenv shell-entry purity) are the `guards` check in `nix/ci/guards.nix`.
- `Lint / Ratchet` runs `mix mydia.ratchet --from-git-merge-base
  origin/main`, which reads git history, and on main pushes the advisory
  `mix_unused` report. It does not compile the app: Mix recompiles only a
  handful of files (about 14). `scripts/ci-restore-test-build.sh --mount`
  bind-mounts the checkout at `/build/source` (Mix records absolute paths)
  and lays the cached `ciInternal.mydiaTestBuild-sqlite` over it with every
  file dated to the epoch, and the job runs Mix in `nix develop .#ci`
  (`nix/ci/README.md`, "Outside the sandbox").

The Wallaby browser suite is the `e2e-browser` check (`nix/ci/tests.nix`),
not a job: nixpkgs chromium and chromedriver over the SQLite test build and
`ciInternal.assets`. CI uploads no screenshots: tests write them only by an
explicit `take_screenshot`, and a local
`nix build .#checks.x86_64-linux.e2e-browser --keep-failed` keeps them under
the path the failed check prints.

### Shards

The SQLite suite runs as four checks (`test-sqlite-{1..4}`) and the
PostgreSQL suite as three (`test-postgres-{1..3}`), each its own job using
`mix test --partitions` (`nix/ci/tests.nix`). SQLite stays at `max_cases: 1`
inside every shard, since the suite shares one writer per database, and each
shard has its own database in its own sandbox. `config/test.exs` suffixes
`MIX_TEST_PARTITION` to the database name, which lets
`scripts/test-partitioned.sh` run the same partitions side by side on one
machine. `--partitions` sorts the test files and deals them out round-robin,
not by duration, so adding a test file can shift later files to another
shard. If one shard runs well over the others, raise the count in
`tests.nix` (`shards "sqlite" 4`) rather than moving files by hand. The tests
do not run with `--cover`.

### Aggregators

The names `Test`, `Test / PostgreSQL` and `Test / E2E Browser` are required
by the main branch ruleset (if one is configured), and they sit on aggregator jobs (`test`,
`test-postgres-result`, `test-e2e-result`). `Test` needs `Guards`,
`Nix / Checks` and `Lint / Ratchet`; the others need `Nix / Checks`. A matrix
leg's result is not addressable through `needs`, so every aggregator gates on
the whole check matrix: a failing Rust check also reds `Test / PostgreSQL`.
The NixOS VM tests are not in that matrix and gate neither. Each has `if: always()` and a step that fails unless
every job it needs concluded `success` or `skipped`, so the aggregator itself
concludes success or failure and never `skipped`. The `Guard the required-check aggregators` step in `Guards` checks
with `yq` that each required name sits on exactly one job whose `if` is
`always()`. See `ci-flakes.md`, "Why the list was short".

### Compile-time config and the test build

Every consumer of `ciInternal.mydiaTestBuild-*` (the shards, `elixir-lint`,
`dialyzer`, `ci-workflow-triggers`, `e2e-browser`, the ratchet) must run Mix
with the same compile-time configuration the build had, or Mix recompiles
every file of the app: it stores each app's compile-time config in the
manifest, and when the `:mydia` app's config differs it recompiles all of it.
The build sets `MYDIA_PREBUILT_NIFS=1`, `MYDIA_PREBUILT_PLUGINS=1` and,
for the PostgreSQL build,
`DATABASE_TYPE=postgres` (the `env` in `nix/ci/elixir.nix`); the checks and
`devShells.ci` take that same `env`.
Anything that varies per shard or per run (partition numbers, database names,
ports, temp paths, `CI`) belongs in `config/runtime.exs`, which Mix does not
track, or in a different app's config, never under `:mydia` in
`config/test.exs`. `config/test.exs` used to put `MIX_TEST_PARTITION` in the
Repo database name, and under the old Actions cache every job that restored
another job's `_build` recompiled all ~1455 files, 3 to 4.5 minutes per job,
until 2026-11-20. "Compiling 1455 files" in a shard log is the symptom. To
check a candidate locally, compile, `touch config/test.exs`, change the
variable and compile again: a handful of files is fine, all of them is this
bug.

### The Actions cache

`ci.yml` does not use the Actions cache; the derivation graph and the binary
cache replace it. `ci-nix.yml` installs Nix through the `nix-ci` action with
`push: 'false'`, so it reads the binary cache and pushes nothing. Nothing uses
magic-nix-cache, which stored every store path as its own Actions cache entry.

## devenv task caching is unsound for external state

Two devenv 2.1.2 semantics that are invisible from `devenv.nix`, verified against
devenv's own `src/modules/processes.nix` and `devenv-tasks/src/types.rs`.

`execIfModified` hashes inputs, so it is only sound when the task's output is a
pure function of those inputs. A task that creates or migrates a database
produces external mutable state the watched paths do not describe, so once it has
succeeded, deleting the database does not make it re-run. `devenv tasks run` has
no `--force`, so there is no escape hatch at the call site. A failed run records
no hash, which is why a broken task retries forever while a succeeded-then-invalidated
one never does.

`(Skipped, Succeeded) => Satisfied` in `types.rs`, so a cache-skipped task
satisfies a `processes.<name>.after = [ "task@succeeded" ]` dependency and the
dependent process starts anyway. `(Failed, Succeeded) => NeverSatisfiable`, so
failures do correctly hold the process down.

Together these turn a safety dependency into a silent no-op. The symptom seen was
`./dev db.setup` printing `{}` and leaving a 0-byte database while exiting 0.

Also, a devenv task dependency on `devenv:processes:postgres@ready` makes devenv
start Postgres whenever the task runs, colliding with the postmaster `./dev up -d`
already owns (`FATAL: lock file "postmaster.pid" already exists`). Poll with
`pg_isready` instead. Polling observes; dependencies start things.
