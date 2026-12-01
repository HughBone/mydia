# The ExUnit suite as sandboxed shards, on top of mydiaTestBuild.
#
#   test-sqlite-{1..4}    `mix test --partitions 4`, SQLite (max_cases 1)
#   test-postgres-{1..3}  `mix test --partitions 3`, PostgreSQL
#   e2e-browser           the Wallaby `:feature` suite in chromium, on top of
#                         the SQLite test build and ciInternal.assets
#
# For PostgreSQL each shard starts its own server on loopback inside the build's network namespace, so the fixed ports never
# collide between shards. There is no network otherwise: a test that needs
# it is tagged :external (excluded in test/test_helper.exs). ExUnit runs with
# --seed 0, so a cached result is reproducible. The output is test.log.
#
# PostgreSQL listens on localhost:5433 as user postgres, the defaults
# config/test.exs falls back to. test.exs is compile-time config for :mydia,
# and Mix recompiles the whole app when that changes, so pointing
# DATABASE_HOST/PORT/USER anywhere else would throw away mydiaTestBuild.
# DATABASE_NAME is read by config/runtime.exs only.
#
# Every shard reads all of test/, so any test edit reruns all seven. The one
# exception is test/ci/workflow_triggers_test.exs, the only test that reads
# .github/workflows: it runs alone in ci-workflow-triggers, so a workflow
# edit reruns that check and not the shards.
{ ... }:

{
  perSystem = { pkgs, lib, ci, ciElixir, mydiaAssetTools, config, ... }:
    let
      inherit (ci) sources;
      inherit (ciElixir) buildSet copyBuild mkCheck heroiconsGitStub;
      inherit (config) ciInternal;
      inherit (import ./mix-lib.nix { inherit pkgs lib; }) setupHome;

      postgresql = pkgs.postgresql_17;

      root = ../..;

      # Files outside the app and test/ that tests read: parity and guard
      # tests over CSS, scripts, the BEAM pins, and the Nix Wasmex lock. A test that
      # reads a repo file missing here fails with :enoent, not a skip;
      # plugins-extra is also globbed at compile time, one test per manifest.
      # .github/workflows is not here: see workflowTriggersTest.
      testReads = lib.fileset.unions [
        sources.pluginsExtra
        (root + "/.elixir-version")
        (root + "/.otp-version")
        (root + "/assets/css")
        (root + "/scripts/build_plugin_index.exs")
        (root + "/scripts/harvest_sonarr_fixtures.exs")
        (root + "/nix/wasmex-Cargo.lock")
      ];

      # The only test that reads .github/workflows. Every workflow edit
      # changes its input, so it runs on its own (ci-workflow-triggers)
      # rather than in a shard, where the same edit would rerun all seven.
      workflowTriggersTest = root + "/test/ci/workflow_triggers_test.exs";

      startPostgres = ''
        mkdir -p $TMPDIR/pg
        initdb --pgdata=$TMPDIR/pg/data --username=postgres --auth=trust \
          --encoding=UTF8 --no-locale > $TMPDIR/pg/initdb.log
        pg_started=1
        if ! pg_ctl --pgdata=$TMPDIR/pg/data --log=$TMPDIR/pg/postgres.log --wait \
          --options="-h 127.0.0.1 -p 5433 -k $TMPDIR/pg" start; then
          cat $TMPDIR/pg/postgres.log >&2
          exit 1
        fi
      '';

      stopServices = ''
        cleanup() {
          if [ -n "''${pg_started:-}" ]; then
            pg_ctl --pgdata=$TMPDIR/pg/data --mode=immediate stop > /dev/null 2>&1 || true
          fi
        }
        trap cleanup EXIT
      '';

      mkShard = { databaseType, partitions, partition }:
        let
          postgres = databaseType == "postgres";
        in
        mkCheck {
          name = "test-${databaseType}-${toString partition}";
          # test/ without its Markdown (no test reads a .md under test/), so a
          # doc edit there does not rerun the shards, and without the
          # workflow test, which ci-workflow-triggers runs.
          set = lib.fileset.unions [
            buildSet
            (lib.fileset.difference sources.elixirTest (lib.fileset.unions [
              (lib.fileset.fileFilter (file: file.hasExt "md") sources.elixirTest)
              workflowTriggersTest
            ]))
            testReads
          ];
          # Tools untagged tests run, all in devenv.nix's packages: ffmpeg
          # and ffprobe (Mydia.Library.Ffmpeg, media fixtures), fpcalc
          # (chromaprint, segment detection), pkill (procps, the ffprobe
          # zombie test) and git.
          inputs = [
            pkgs.curl
            pkgs.ffmpeg
            pkgs.chromaprint
            pkgs.procps
            pkgs.git
          ] ++ lib.optional postgres postgresql;
          log = "test.log";
          extraEnv = {
            MIX_TEST_PARTITION = toString partition;
            # There is no /etc/ssl in the sandbox; test/test_helper.exs loads
            # this into OTP's trust store.
            SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
            # A reproducible run shape: the GitHub runner's 4 cores on every
            # machine, so PostgreSQL's max_cases (the schedulers, capped in
            # test_helper.exs) and the async interleaving match CI's.
            ERL_FLAGS = "+S 4";
          } // lib.optionalAttrs postgres {
            DATABASE_TYPE = "postgres";
            DATABASE_NAME = "mydia_test";
          };
          script = ''
            ${copyBuild ciInternal."mydiaTestBuild-${databaseType}"}
            ${stopServices}
            ${lib.optionalString postgres startPostgres}

            mix do loadpaths --no-deps-check + ecto.create + ecto.migrate
            ${lib.optionalString postgres "mix do loadpaths --no-deps-check + ecto.migrations"}
            mix do loadpaths --no-deps-check + test \
              --partitions ${toString partitions} --warnings-as-errors --seed 0
          '';
        };

      shards = databaseType: partitions:
        lib.listToAttrs (map
          (partition: {
            name = "test-${databaseType}-${toString partition}";
            value = mkShard { inherit databaseType partitions partition; };
          })
          (lib.range 1 partitions));

      # priv/static/assets as `mix assets.deploy` leaves it (app.css, app.js,
      # their digests), for e2e-browser: without it the LiveView socket never
      # connects and every geometry assertion measures an unstyled page.
      # Built the package's way (nix/packages/flake-module.nix, shared as
      # mydiaAssetTools): npmConfigHook runs `npm ci` offline from the
      # package's npmDeps, and the Tailwind and esbuild wrappers find the
      # pinned binaries at the _build paths they would download to. It runs
      # on top of the test build because package-lock.json resolves phoenix,
      # phoenix_html and phoenix_live_view from ../deps, esbuild's NODE_PATH
      # reads deps/, and Tailwind's heroicons plugin reads deps/heroicons.
      assets = pkgs.stdenv.mkDerivation {
        pname = "mydia-assets";
        version = "0";
        src = sources.toSource (lib.fileset.unions [ buildSet sources.assets ]);
        env = ciElixir.env;
        inherit (mydiaAssetTools) npmDeps;
        npmRoot = "assets";
        nativeBuildInputs = [
          ci.beamPackages.erlang
          ci.beamPackages.elixir
          pkgs.nodejs
          pkgs.npmHooks.npmConfigHook
        ];
        dontConfigure = true;
        dontFixup = true;

        # The implicit postPatch runs before postPatchHooks, so deps/ is in
        # place when npmConfigHook runs `npm ci`.
        postPatch = copyBuild ciInternal.mydiaTestBuild-sqlite;

        buildPhase = ''
          runHook preBuild
          ${setupHome}
          ln -sf ${mydiaAssetTools.esbuild}/bin/esbuild _build/esbuild-${mydiaAssetTools.platformSuffix}
          ln -sf ${mydiaAssetTools.tailwindcss_4}/bin/tailwindcss \
            _build/tailwind-${mydiaAssetTools.platformSuffix}-${mydiaAssetTools.tailwindVersion}
          mix do loadpaths --no-deps-check + assets.deploy
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          cp -r priv/static/assets $out
          runHook postInstall
        '';
      };

      # The Wallaby feature suite (`:feature`, excluded from the shards) in
      # chromium, through scripts/run-feature-tests.sh as a developer runs it.
      # Its compile-time MYDIA_* environment is ciElixir.env, the test
      # build's own, so Mix compiles nothing. CI=true selects config/test.exs's
      # CI capabilities (--no-sandbox: chromium's own sandbox cannot start in
      # the build's). The fontconfig is devenv's, so text widths match
      # `./dev feature-test`. The script's DB setup and `mix test` run
      # without --no-deps-check, hence heroiconsGitStub. --seed 0 keeps a
      # rerun in the same order.
      #
      # A failed build has no $out, so on failure the screenshots
      # (config/test.exs :screenshot_dir) are copied to a fixed path in the
      # build directory, which a local `nix build --keep-failed` keeps; CI
      # does not collect them. Only an explicit take_screenshot writes one:
      # Wallaby's screenshot_on_failure applies to its `feature` macro, and
      # MydiaWeb.FeatureCase tests use plain `test`.
      e2eBrowser = mkCheck {
        name = "e2e-browser";
        set = lib.fileset.unions [
          buildSet
          (lib.fileset.difference sources.elixirTest (lib.fileset.unions [
            (lib.fileset.fileFilter (file: file.hasExt "md") sources.elixirTest)
            workflowTriggersTest
          ]))
          testReads
          (root + "/scripts/run-feature-tests.sh")
        ];
        inputs = [ pkgs.chromium pkgs.chromedriver pkgs.git ];
        log = "test.log";
        extraEnv = {
          CI = "true";
          CHROME_PATH = "${pkgs.chromium}/bin/chromium";
          CHROMEDRIVER_PATH = "${pkgs.chromedriver}/bin/chromedriver";
          MYDIA_FEATURE_TEST_FONTCONFIG = "${import ../feature-test-fontconfig.nix { inherit pkgs lib; }}";
          SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
        };
        script = ''
          ${copyBuild ciInternal.mydiaTestBuild-sqlite}
          ${heroiconsGitStub}
          cp -r ${assets} priv/static/assets
          chmod -R u+w priv/static/assets

          # bash explicitly: the sandbox has no /usr/bin/env for the shebang.
          if ! bash scripts/run-feature-tests.sh --only feature --seed 0; then
            if [ -d tmp/wallaby_screenshots ]; then
              cp -r tmp/wallaby_screenshots $TMPDIR/wallaby-screenshots
              echo "Wallaby screenshots: $TMPDIR/wallaby-screenshots" \
                "(in the build directory nix build --keep-failed keeps)"
            else
              echo "No Wallaby screenshots: no test wrote tmp/wallaby_screenshots"
            fi
            exit 1
          fi
        '';
      };
    in
    {
      ciChecks = shards "sqlite" 4 // shards "postgres" 3 // {
        e2e-browser = e2eBrowser;

        # workflow_triggers_test.exs, taken out of the shards. It needs no
        # services.
        ci-workflow-triggers = mkCheck {
          name = "ci-workflow-triggers";
          set = lib.fileset.unions [
            buildSet
            (root + "/test/test_helper.exs")
            workflowTriggersTest
            (root + "/.github/workflows")
          ];
          log = "test.log";
          extraEnv.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
          script = ''
            ${copyBuild ciInternal.mydiaTestBuild-sqlite}
            mix do loadpaths --no-deps-check + ecto.create + ecto.migrate
            mix do loadpaths --no-deps-check + test \
              test/ci/workflow_triggers_test.exs --warnings-as-errors --seed 0
          '';
        };

      };

      # Build-time inputs every shard shares. None is in a shard's output
      # closure, so pushing a shard never uploads them; exposed here, the CI
      # planner builds and pushes each once. assets is e2e-browser's alone,
      # exposed so it is pinned and cached like the rest.
      ciInternal = {
        inherit assets;
      };
    };
}
