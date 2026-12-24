defmodule MydiaWeb.ImportMCPControllerTest do
  use MydiaWeb.ConnCase, async: false

  use Oban.Testing, repo: Mydia.Repo

  import Mydia.MediaFixtures
  import Mydia.MetadataStub
  import Mydia.SettingsFixtures
  alias Mydia.{Accounts, Repo}
  alias Mydia.Library.{ImportCandidate, MediaFile}

  setup :setup_metadata_stub

  setup %{conn: conn} do
    user = Mydia.AccountsFixtures.admin_user_fixture()
    {:ok, _, key} = Accounts.create_api_key(user.id, %{name: "Imports", permissions: ["admin"]})
    {:ok, conn: put_req_header(conn, "x-api-key", key)}
  end

  defp rpc(conn, method, params) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 9, method: method, params: params}))
  end

  defp tool(conn, name, args, failed \\ false) do
    assert %{"id" => 9, "result" => %{"isError" => ^failed, "content" => [%{"text" => text}]}} =
             conn |> rpc("tools/call", %{name: name, arguments: args}) |> json_response(200)

    Jason.decode!(text)
  end

  test "requires a header key, rejects browser origins and negotiates discovery", %{conn: conn} do
    assert rpc(build_conn(), "tools/list", %{}).status == 401

    assert rpc(put_req_header(conn, "origin", "https://example.com"), "tools/list", %{}).status ==
             403

    assert %{"result" => %{"protocolVersion" => "2025-06-18"}} =
             rpc(conn, "initialize", %{protocolVersion: "2025-06-18"}) |> json_response(200)

    assert %{"result" => %{"tools" => tools}} = rpc(conn, "tools/list", %{}) |> json_response(200)
    assert Enum.any?(tools, &(&1["name"] == "import_candidate"))
    assert %{"error" => _} = tool(conn, "scan_library", %{library_id: "bad"}, true)

    assert conn
           |> put_req_header("content-type", "application/json")
           |> post(
             "/api/mcp",
             Jason.encode!(%{jsonrpc: "2.0", method: "notifications/initialized"})
           )
           |> response(202) == ""
  end

  @tag :tmp_dir
  test "scopes discovery, matching and inbox to the exact folder", %{conn: conn, tmp_dir: root} do
    library = library_path_fixture(%{path: root, type: "movies"})
    folder = "A%_"
    File.mkdir!(Path.join(root, folder))
    File.write!(Path.join([root, folder, "Matrix.1999.mkv"]), "x")
    File.write!(Path.join(root, "Other.2001.mkv"), "x")
    File.ln_s!(root, Path.join([root, folder, "cycle"]))

    sibling =
      import_candidate_fixture(%{
        library_path_id: library.id,
        relative_path: "ABC/other.mkv",
        media_type: "movie"
      })

    for invalid <- ["../escape", root, "A%_/cycle", "missing"] do
      assert %{"error" => _} =
               tool(conn, "scan_library", %{library_id: library.id, folder: invalid}, true)
    end

    args = %{library_id: library.id, folder: folder}
    assert %{"id" => id} = tool(conn, "scan_library", args)
    assert %{"error" => _} = tool(conn, "scan_library", args, true)
    assert [job] = all_enqueued(worker: Mydia.Jobs.ImportRun)
    assert :ok = Mydia.Jobs.ImportRun.perform(job)

    assert %{"status" => "done", "files_discovered" => 1} =
             tool(conn, "scan_status", %{run_id: id})

    assert %{"items" => [%{"relative_path" => "A%_/Matrix.1999.mkv"}]} =
             tool(conn, "list_candidates", args)

    assert Repo.reload!(sibling).attempts == 0
    assert is_nil(Repo.reload!(sibling).provider_id)
    assert %{"libraries" => libraries} = tool(conn, "list_libraries", %{})
    assert Enum.any?(libraries, &(&1["id"] == library.id))
  end

  @tag :tmp_dir
  test "reports a failure, finds metadata, imports one file and returns its committed ID", %{
    conn: conn,
    tmp_dir: root
  } do
    library = library_path_fixture(%{path: root, type: "movies"})
    File.write!(Path.join(root, "Film.mkv"), "x")

    c =
      import_candidate_fixture(%{
        library_path_id: library.id,
        relative_path: "Film.mkv",
        media_type: "movie",
        size: 1,
        last_error: "ambiguous title"
      })

    assert %{"items" => [%{"reason" => "ambiguous title"}]} =
             tool(conn, "list_candidates", %{library_id: library.id})

    assert %{"error" => message} = tool(conn, "import_candidate", %{candidate_id: c.id}, true)
    assert message =~ "search_matches"

    assert %{"matches" => [%{"provider" => "tmdb", "provider_id" => id} | _]} =
             tool(conn, "search_matches", %{candidate_id: c.id, query: "Film"})

    args = %{candidate_id: c.id, provider: "tmdb", provider_id: id}

    assert %{"status" => "imported", "file" => %{"id" => file_id}} =
             tool(conn, "import_candidate", args)

    assert Repo.get!(MediaFile, file_id).relative_path == c.relative_path
    refute Repo.get(ImportCandidate, c.id)
    assert %{"error" => _} = tool(conn, "import_candidate", args, true)
  end

  test "episode edits are validated and persisted", %{conn: conn} do
    library = library_path_fixture(%{type: "series"})
    c = import_candidate_fixture(%{library_path_id: library.id, media_type: "tv_show"})
    args = %{candidate_id: c.id, season: 0, episode: 3}
    assert %{"error" => _} = tool(conn, "set_episode", %{args | episode: -1}, true)
    assert %{"parsed_info" => %{"episodes" => [3]}} = tool(conn, "set_episode", args)
    assert Repo.reload!(c).parsed_info["season"] == 0
  end

  test "download retry stays pending until imported_at is recorded", %{conn: conn} do
    now = DateTime.utc_now(:second)

    download =
      Mydia.DownloadsFixtures.download_fixture(%{
        completed_at: now,
        import_failed_at: now,
        import_last_error: "mount missing"
      })

    args = %{download_id: download.id}

    assert %{"items" => [%{"import_last_error" => "mount missing"}]} =
             tool(conn, "list_download_problems", %{})

    assert %{"status" => "queued", "job_id" => job_id} = tool(conn, "retry_download_import", args)

    assert %{"job" => %{"state" => "available"}} =
             tool(conn, "download_status", Map.put(args, :job_id, job_id))

    assert %{"status" => "pending"} = tool(conn, "download_status", args)
    assert %{"error" => _} = tool(conn, "retry_download_import", args, true)
    {:ok, _} = Mydia.Downloads.update_download(Repo.reload!(download), %{imported_at: now})
    assert %{"status" => "imported"} = tool(conn, "download_status", args)
  end

  @tag :tmp_dir
  test "a partially imported pack accepts only its own files and episodes and reports completion",
       %{conn: conn, tmp_dir: root} do
    dest = Path.join(root, "library")
    File.mkdir!(dest)
    library = library_path_fixture(%{type: "series", path: dest, monitored: true})
    show = media_item_fixture(%{type: "tv_show"})
    episode = episode_fixture(%{media_item_id: show.id, season_number: 1, episode_number: 2})
    file = Path.join(root, "unknown.mkv")
    File.write!(file, "content")
    now = DateTime.utc_now(:second)

    download =
      Mydia.DownloadsFixtures.download_fixture(%{
        media_item_id: show.id,
        library_path_id: library.id,
        completed_at: now,
        imported_at: now,
        match_status: "unresolved_files",
        metadata: %{"unresolved_files" => [%{"path" => file, "name" => "unknown.mkv"}]}
      })

    args = %{download_id: download.id}
    assert %{"status" => "unresolved_files"} = tool(conn, "download_status", args)

    assert %{"files" => [%{"path" => ^file}], "episodes" => [_]} =
             tool(conn, "download_files", args)

    for bad <- [
          %{path: file},
          %{path: file, episode_id: Ecto.UUID.generate()},
          %{path: "/other.mkv", episode_id: episode.id}
        ] do
      assert %{"error" => _} =
               tool(conn, "map_download_files", Map.put(args, :mappings, [bad]), true)
    end

    refute_enqueued(worker: Mydia.Jobs.MediaImport)
    mapping = %{path: file, episode_id: episode.id}

    assert %{"status" => "queued"} =
             tool(conn, "map_download_files", Map.put(args, :mappings, [mapping]))

    assert [job] = all_enqueued(worker: Mydia.Jobs.MediaImport)
    assert {:ok, :imported} = Mydia.Jobs.MediaImport.perform(job)
    assert %{"status" => "imported"} = tool(conn, "download_status", args)
    assert [_] = Mydia.Library.list_media_files(episode_id: episode.id)
  end
end
