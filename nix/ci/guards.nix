# Repository guards that read files and nothing else.
#
#   guards          the file-only steps of ci.yml's old `Guards` job: the Rust
#                   toolchain pin, the Rust lint tables, the Docker
#                   build-identity placement, the pre-migration backup task
#                   and shell-entry purity. The step that runs yq over the
#                   workflows (the required-check aggregators) stays in the
#                   `Guards` job: a check over .github/workflows would rerun
#                   on every workflow edit for no gain.
#   ci-crate-list   scripts/check-rust.sh's manifest glob and the crate list
#                   in nix/ci/rust.nix name the same crates.
#
# Each guard strips full-line comments before matching where the original
# step did. Matching the raw source has already caused two defects: a guard
# regex that matched the comment explaining the code it described, and a
# guard search string that appeared verbatim in a comment inside the block it
# scans. Both would have made CI permanently red, and the workaround each
# time (contorting the prose to dodge the guard) is backwards; narrowing a
# guard's regex to avoid a comment also opens an evasion gap in the code
# match.
{ ... }:

{
  perSystem = { pkgs, lib, ci, ciRust, ... }:
    let
      inherit (ci) sources;
      fs = lib.fileset;
      root = ../..;

      mixLib = import ./mix-lib.nix { inherit pkgs lib; };

      check = { name, set, script, inputs ? [ ] }:
        mixLib.mkLogCheck {
          inherit name script;
          env = { LANG = "C.UTF-8"; };
          src = sources.toSource set;
          nativeBuildInputs = inputs;
        };

      # Every Cargo manifest and clippy config in the tree: the lint-table
      # guard walks the whole repo for both.
      lintManifests = fs.fileFilter
        (f: f.name == "Cargo.toml" || f.name == "clippy.toml" || f.name == ".clippy.toml")
        root;

      nixCrateList = pkgs.writeText "rust-nix-crate-dirs" (lib.concatLines (lib.filter
        (d: lib.hasPrefix "native/" d)
        ciRust.crateDirs));
    in
    {
      ciChecks.guards = check {
        name = "guards";
        set = fs.unions [
          (root + "/devenv.nix")
          (root + "/lib/mix/tasks/mydia.backup_before_migrate.ex")
          (root + "/rust-lints.toml")
          (root + "/scripts/check-rust-lints.sh")
          (root + "/scripts/check_rust_lints.py")
          (root + "/scripts/test-check-rust-lints.sh")
          lintManifests
        ];
        inputs = [ pkgs.python3 pkgs.git pkgs.gawk ];
        script = ''
          FAIL=0

          # The Rust version lives in rust-toolchain.toml alone. Each
          # pattern matches one mechanism that used to hold a hand-copied
          # pin. Keep them narrow; these files are full of unrelated Elixir,
          # NDK and build-tools versions. See issue #252.
          echo "==> Rust toolchain pin"
          if grep -nE '^[[:space:]]*version[[:space:]]*=[[:space:]]*"[0-9]' devenv.nix; then
            echo "::error::devenv.nix names a version literal; read it from rust-toolchain.toml"
            FAIL=1
          fi
          # Every first-party crate carries a copy of rust-lints.toml's
          # tables. The negative test lists the manifests with git ls-files.
          echo "==> Rust lint tables"
          patchShebangs --build scripts > /dev/null
          git init --quiet
          git add -A
          scripts/check-rust-lints.sh || FAIL=1
          scripts/test-check-rust-lints.sh || FAIL=1

          # This task runs from devenv's mydia:ecto against a database that
          # may have no tables yet. Booting the supervision tree there is
          # fatal, because ClientHealth.init/1 queries
          # download_client_configs synchronously, and the failure leaves
          # fresh worktrees unmigrated forever rather than retrying. It needs
          # the repo and nothing else.
          echo "==> Pre-migration backup task"
          if grep -vE '^[[:space:]]*#' lib/mix/tasks/mydia.backup_before_migrate.ex | grep -nE 'app\.start'; then
            echo "::error::mydia.backup_before_migrate must not start the application; use Ecto.Migrator.with_repo/2"
            FAIL=1
          fi

          # Shell entry must not boot the app or start a service. mydia:ecto
          # does both: it runs the backup task and, under Postgres, needs a
          # live server. Attaching it to enterShell is what made every fresh
          # worktree fail on entry and what spawned a second postmaster
          # beside `./dev up -d`. It belongs to processes.phoenix.after and
          # `./dev db.setup`, and nothing else stops someone deleting that
          # `after`, which would silently restore the original crash
          # (phoenix booting against an unmigrated database) with CI green,
          # so the positive invariant is guarded too.
          echo "==> Shell-entry purity"
          BLOCK=$(awk '/"mydia:ecto" = \{/,/^    \};/' devenv.nix | grep -vE '^[[:space:]]*#' || true)
          if [ -z "$BLOCK" ]; then
            echo "::error::guard could not locate the mydia:ecto block in devenv.nix"
            FAIL=1
          else
            if echo "$BLOCK" | grep -n 'before = onEnterShell'; then
              echo "::error::mydia:ecto must not run on shell entry; it belongs to processes.phoenix.after"
              FAIL=1
            fi
            if echo "$BLOCK" | grep -n 'devenv:processes:postgres'; then
              echo "::error::mydia:ecto must not depend on the postgres process; a task dependency starts a second postmaster"
              FAIL=1
            fi
          fi
          # Full-line comments dropped, so a commented-out `after` fails.
          if ! grep -vE '^[[:space:]]*#' devenv.nix \
            | grep -q 'processes\.phoenix\.after = \[ "mydia:ecto@succeeded" \]'; then
            echo "::error::phoenix must wait for mydia:ecto@succeeded, or it boots against an unmigrated database"
            FAIL=1
          fi

          exit "$FAIL"
        '';
      };

      # The two lists, one directory per line, compared as sorted text.
      # server/ is not in the script's glob and is left out of rust.nix's
      # side; it is a workspace with checks of its own.
      ciChecks.ci-crate-list = check {
        name = "ci-crate-list";
        set = fs.unions [
          (root + "/scripts/check-rust.sh")
          (fs.fileFilter (f: f.name == "Cargo.toml") (root + "/native"))
        ];
        script = ''
          bash scripts/check-rust.sh --list | sort > "$TMPDIR/script"
          sort ${nixCrateList} > "$TMPDIR/nix"
          if ! diff -u --label scripts/check-rust.sh "$TMPDIR/script" \
            --label nix/ci/rust.nix "$TMPDIR/nix"; then
            echo "::error::scripts/check-rust.sh and nix/ci/rust.nix list different crates (lines above: - only in the script's glob, + only in rust.nix). Add the crate to the crates list in nix/ci/rust.nix, or remove the stale entry."
            exit 1
          fi
          echo "scripts/check-rust.sh and nix/ci/rust.nix agree on $(wc -l < "$TMPDIR/script") crates"
        '';
      };
    };
}
