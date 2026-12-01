defmodule Mydia.Downloads.BuiltIn.ConfigTest do
  use ExUnit.Case, async: true

  alias Mydia.Config.Schema.BuiltInTorrent
  alias Mydia.Downloads.BuiltIn.Config

  # `fields` are the section's values (what the layered config resolved);
  # `:env` in opts is the raw environment, read only for warnings, reserved
  # names and the interface override.
  #
  # rqbit is "installed" and nothing is recorded in the state directory unless
  # a test says otherwise, so the auto-enable rule does not depend on the
  # machine running the tests.
  defp load(fields, types, opts \\ []) do
    {env, opts} = Keyword.pop(opts, :env, %{})

    opts =
      opts
      |> Keyword.put_new(:find_executable, fn "rqbit" -> "/bin/rqbit" end)
      |> Keyword.put_new(:file_exists?, fn _path -> false end)

    Config.from_runtime(struct!(BuiltInTorrent, fields), env, types, opts)
  end

  defp no_rqbit, do: [find_executable: fn "rqbit" -> nil end]

  defp remembered, do: [file_exists?: &(&1 == "/config/rqbit/enabled")]

  describe "from_runtime/4 auto-enable" do
    test "is on for a new install, one with no other download client" do
      assert %Config{enabled?: true, explicit: nil} = load([], [])
    end

    test "is off for an existing install with a client of any kind" do
      for type <-
            [:qbittorrent, :transmission, :rqbit, :rtorrent, :debrid, :blackhole] ++
              [:sabnzbd, :nzbget] do
        assert %Config{enabled?: false} = load([], [type]), inspect(type)
      end
    end

    test "stays on once recorded, whatever clients are added later" do
      assert %Config{enabled?: true} = load([], [:qbittorrent, :sabnzbd], remembered())
      assert %Config{enabled?: true} = load([], :unknown, remembered())
      assert %Config{enabled?: true} = load([], [:qbittorrent], remembered() ++ no_rqbit())
    end

    test "the record is looked for under the section's state_path" do
      opts = [file_exists?: &(&1 == "/state/enabled")]
      assert %Config{enabled?: true} = load([state_path: "/state"], [:x], opts)
      assert %Config{enabled?: false} = load([], [:x], opts)
      assert Config.marker_path(%Config{state_dir: "/state"}) == "/state/enabled"
    end

    test "enabled: false turns a recorded install off" do
      assert %Config{enabled?: false, explicit: false} =
               load([enabled: false], [], remembered())
    end

    test "is off when rqbit is not installed" do
      assert %Config{enabled?: false, rqbit_missing?: true} = load([], [], no_rqbit())
    end

    test "names a missing rqbit only when it is what keeps a new install off" do
      assert %Config{rqbit_missing?: false} = load([], [])
      assert %Config{rqbit_missing?: false} = load([], [:qbittorrent], no_rqbit())
      assert %Config{rqbit_missing?: false} = load([], :unknown, no_rqbit())
      assert %Config{rqbit_missing?: false} = load([enabled: false], [], no_rqbit())
      assert %Config{rqbit_missing?: false} = load([], [], remembered() ++ no_rqbit())
    end

    test "an explicit true turns it on even without rqbit on the PATH" do
      assert %Config{enabled?: true, explicit: true} = load([enabled: true], [], no_rqbit())
    end

    test "stays off when the configured clients could not be read" do
      assert %Config{enabled?: false} = load([], :unknown)
      assert %Config{enabled?: true} = load([enabled: true], :unknown)
    end

    test "enabled forces either way" do
      assert %Config{enabled?: true} = load([enabled: true], [:qbittorrent])
      assert %Config{enabled?: false} = load([enabled: false], [])
    end

    test "an unrecognised MYDIA_TORRENT_ENABLED warns" do
      config = load([], [], env: %{"MYDIA_TORRENT_ENABLED" => "maybe"})
      assert config.enabled?
      assert {:invalid_enabled, "maybe"} in config.warnings

      assert %Config{enabled?: false} =
               load([], [:rtorrent], env: %{"MYDIA_TORRENT_ENABLED" => "maybe"})
    end

    test "recognised or blank MYDIA_TORRENT_ENABLED spellings do not warn" do
      for value <- ~w(true TRUE 1 yes On false off 0) ++ ["", " "] do
        assert %Config{warnings: []} = load([], [], env: %{"MYDIA_TORRENT_ENABLED" => value}),
               value
      end
    end
  end

  # Clients are looked up by name, so the built-in client never runs beside
  # another client that has its name.
  describe "from_runtime/4 reserved name" do
    test "a recorded install is kept off, with a warning, when the name is taken" do
      config = load([], [:sabnzbd], [{:name_taken, true} | remembered()])
      refute config.enabled?
      assert {:reserved_name_taken} in config.warnings
    end

    test "an explicit true is kept off too" do
      config = load([enabled: true], [:sabnzbd], name_taken: true)
      refute config.enabled?
      assert {:reserved_name_taken} in config.warnings
    end

    test "no warning when it was off anyway" do
      assert %Config{enabled?: false, warnings: []} = load([], [:qbittorrent], name_taken: true)
      assert %Config{warnings: []} = load([], [], [{:name_taken, true} | no_rqbit()])
      assert %Config{warnings: []} = load([], :unknown, name_taken: true)
      assert %Config{warnings: []} = load([enabled: false], [], name_taken: true)
    end

    test "a free name changes nothing" do
      assert %Config{enabled?: true, warnings: []} = load([], [], name_taken: false)
    end
  end

  describe "from_runtime/4 values" do
    test "min_free_space_bytes is decimal gigabytes, 5 GB by default" do
      assert load([], []).min_free_space_bytes == 5_000_000_000
      assert load([min_free_space_gb: 12], []).min_free_space_bytes == 12_000_000_000
      assert load([min_free_space_gb: 0], []).min_free_space_bytes == 0
    end

    test "a bad port in the environment warns" do
      config =
        load([], [], env: %{"MYDIA_TORRENT_PORT" => "nope", "MYDIA_TORRENT_API_PORT" => "70000"})

      assert {:invalid_port, "nope"} in config.warnings
      assert {:invalid_api_port, "70000"} in config.warnings
      assert %Config{warnings: []} = load([], [], env: %{"MYDIA_TORRENT_PORT" => "6881"})
      assert %Config{warnings: []} = load([], [], env: %{"MYDIA_TORRENT_PORT" => " "})
      assert %Config{warnings: []} = load([], [], env: %{"MYDIA_TORRENT_PORT" => " 51413 "})
    end

    test "a bad priority in the environment warns" do
      for bad <- ["first", "0", "-1", "2.5"] do
        config = load([], [], env: %{"MYDIA_TORRENT_PRIORITY" => bad})
        assert {:invalid_priority, bad} in config.warnings
      end

      for good <- ["1", " 7 ", " "] do
        assert %Config{warnings: []} = load([], [], env: %{"MYDIA_TORRENT_PRIORITY" => good})
      end
    end

    test "a bad disk reserve in the environment warns" do
      for bad <- ["lots", "-1", "2.5"] do
        config = load([], [], env: %{"MYDIA_TORRENT_MIN_FREE_SPACE_GB" => bad})
        assert {:invalid_min_free_space, bad} in config.warnings
      end

      for good <- ["0", "12", " 7 ", " "] do
        config = load([], [], env: %{"MYDIA_TORRENT_MIN_FREE_SPACE_GB" => good})
        assert config.warnings == [], inspect(good)
      end
    end

    test "rate limits convert from KiB/s to bytes per second, nil meaning unlimited" do
      config = load([download_limit_kib: 2048, upload_limit_kib: 16], [])
      assert config.download_limit_bps == 2_097_152
      assert config.upload_limit_bps == 16_384

      unlimited = load([], [])
      assert unlimited.download_limit_bps == nil
      assert unlimited.upload_limit_bps == nil
    end

    test "a bad rate limit in the environment warns" do
      config =
        load([], [],
          env: %{
            "MYDIA_TORRENT_DOWNLOAD_LIMIT" => "fast",
            "MYDIA_TORRENT_UPLOAD_LIMIT" => "15"
          }
        )

      assert {:invalid_download_limit, "fast"} in config.warnings
      assert {:invalid_upload_limit, "15"} in config.warnings

      assert %Config{warnings: []} =
               load([], [], env: %{"MYDIA_TORRENT_DOWNLOAD_LIMIT" => " 100 "})
    end
  end

  describe "restart_key/1" do
    test "priority defaults to 10 and never restarts the engine" do
      assert load([], []).priority == 10
      assert load([priority: 2], []).priority == 2
      assert Config.restart_key(load([priority: 2], [])) == Config.restart_key(load([], []))
    end
  end

  describe "child_env_unset/1" do
  end
end
