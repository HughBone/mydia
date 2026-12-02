defmodule Mydia.Downloads.Queue.ManualTorrentGrabTest do
  @moduledoc """
  An uploaded `.torrent` (the `:torrent_file` grab option, see
  `Mydia.Downloads.ManualRelease`) reaches the client as the file itself, not
  as the magnet recorded on the download row.

  `async: false`: the adapter registry is global.
  """
  use Mydia.DataCase, async: false

  import Mydia.DownloadsFixtures, only: [torrent_file_fixture: 0]
  import Mydia.MediaFixtures
  import Mydia.SettingsFixtures

  alias Mydia.Downloads.{ManualRelease, Queue, TorrentHash}
  alias Mydia.Downloads.Client.{Error, Registry}

  defmodule RecordingAdapter do
    @behaviour Mydia.Downloads.Client

    @impl true
    def add_torrent(_config, torrent, _opts) do
      send(:persistent_term.get({__MODULE__, :pid}), {:add, torrent})
      {:ok, "recorded-id"}
    end

    @impl true
    def supported_protocols, do: [:torrent]
    @impl true
    def test_connection(_config), do: {:ok, %{version: "1.0.0", api_version: "1.0"}}
    @impl true
    def get_status(_config, _client_id), do: {:error, Error.not_found("missing")}
    @impl true
    def list_torrents(_config, _opts), do: {:ok, []}
    @impl true
    def remove_torrent(_config, _client_id, _opts), do: :ok
    @impl true
    def pause_torrent(_config, _client_id), do: :ok
    @impl true
    def resume_torrent(_config, _client_id), do: :ok
  end

  setup do
    previous_config = Application.get_env(:mydia, :runtime_config)
    # No runtime (env-configured) clients, so the DB fixture is the only one.
    Application.put_env(:mydia, :runtime_config, %Mydia.Config.Schema{
      server: %Mydia.Config.Schema.Server{},
      database: %Mydia.Config.Schema.Database{},
      auth: %Mydia.Config.Schema.Auth{},
      media: %Mydia.Config.Schema.Media{},
      downloads: %Mydia.Config.Schema.Downloads{},
      logging: %Mydia.Config.Schema.Logging{},
      oban: %Mydia.Config.Schema.Oban{},
      download_clients: []
    })

    :persistent_term.put({RecordingAdapter, :pid}, self())
    previous = Registry.lookup(:transmission)
    Registry.register(:transmission, RecordingAdapter)

    on_exit(fn ->
      :persistent_term.erase({RecordingAdapter, :pid})

      if previous,
        do: Registry.register(:transmission, previous),
        else: Registry.unregister(:transmission)

      if previous_config,
        do: Application.put_env(:mydia, :runtime_config, previous_config),
        else: Application.delete_env(:mydia, :runtime_config)
    end)

    :ok
  end

  test "sends the uploaded file, with the same info hash" do
    download_client_config_fixture(%{type: "transmission"})
    movie = media_item_fixture(%{type: "movie"})
    body = torrent_file_fixture()
    {:ok, result, body} = ManualRelease.from_torrent_file(body, "Some.Movie.2020.torrent")

    assert {:ok, _config, "recorded-id", :torrent, _selection} =
             Queue.select_and_add_to_client(result,
               media_item_id: movie.id,
               download_type: :torrent,
               torrent_file: body
             )

    assert_received {:add, {:file, sent}}
    assert TorrentHash.extract({:file, sent}) == TorrentHash.extract({:file, body})
  end
end
