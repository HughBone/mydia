defmodule MydiaWeb.MediaLive.Show.ManualAddEvents do
  @moduledoc """
  Events for the manual search dialog's "Add your own" panel: grabbing a
  pasted magnet link or an uploaded `.torrent` file for the dialog's target.

  Both build a result with `Mydia.Downloads.ManualRelease` and start it through
  `SearchEvents.grab_release/3`, the same path an indexer result takes. The
  grab's outcome arrives as the usual `:grab_*` broadcast, which
  `track_outcome/4` folds into `ManualAdd` so the panel can show it.
  """

  use Gettext, backend: MydiaWeb.Gettext

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [cancel_upload: 3, consume_uploaded_entries: 3]

  alias Mydia.Downloads.ManualRelease
  alias MydiaWeb.Live.Authorization
  alias MydiaWeb.MediaLive.Show.{ManualAdd, SearchEvents}

  @upload :torrent_file

  @doc """
  Registers the `.torrent` upload. `accept: :any` because `accept:` resolves
  extensions through `MIME.has_type?/1`, and registering a type meant a
  compile-time `config :mime` that isolated dependency builds cannot see
  (see dependency_compile_env_test.exs). `ManualRelease.from_torrent_file/2`
  checks the bytes.
  """
  def allow_upload(socket) do
    Phoenix.LiveView.allow_upload(socket, @upload,
      accept: :any,
      max_entries: 1,
      max_file_size: ManualRelease.max_torrent_bytes()
    )
  end

  @doc "Routes a `manual_add_*` event (the prefix already stripped)."
  def handle_event("toggle", params, socket), do: toggle(params, socket)
  def handle_event("tab", params, socket), do: set_tab(params, socket)
  def handle_event("validate", params, socket), do: validate(params, socket)
  def handle_event("cancel_file", params, socket), do: cancel_file(params, socket)
  def handle_event("grab_magnet", params, socket), do: grab_magnet(params, socket)
  def handle_event("grab_torrent", params, socket), do: grab_torrent_file(params, socket)

  def toggle(_params, socket) do
    {:noreply, update_state(socket, &%{&1 | open?: not &1.open?, error: nil})}
  end

  def set_tab(%{"tab" => tab}, socket) when tab in ["magnet", "file"] do
    {:noreply, update_state(socket, &%{&1 | tab: String.to_existing_atom(tab), error: nil})}
  end

  def set_tab(_params, socket), do: {:noreply, socket}

  # phx-change for both forms. The upload needs it to register a selection;
  # the magnet field keeps its text so a re-render never wipes it.
  def validate(params, socket) do
    magnet = Map.get(params, "magnet", socket.assigns.manual_add.magnet)
    {:noreply, update_state(socket, &%{&1 | magnet: magnet, error: nil})}
  end

  def cancel_file(%{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, @upload, ref)}
  end

  def grab_magnet(%{"magnet" => magnet}, socket) do
    with :ok <- Authorization.authorize_manage_downloads(socket) do
      case ManualRelease.from_magnet(magnet) do
        {:ok, result} ->
          socket
          |> update_state(&%{&1 | magnet: magnet})
          |> start_grab(result, [])

        {:error, :invalid_magnet} ->
          {:noreply,
           update_state(
             socket,
             &%{
               &1
               | magnet: magnet,
                 error: gettext("That doesn't look like a magnet link (magnet:?xt=urn:btih:…)")
             }
           )}
      end
    else
      {:unauthorized, socket} -> {:noreply, socket}
    end
  end

  def grab_torrent_file(_params, socket) do
    with :ok <- Authorization.authorize_manage_downloads(socket) do
      socket |> consume_torrent() |> grab_parsed_torrent(socket)
    else
      {:unauthorized, socket} -> {:noreply, socket}
    end
  end

  # consume_uploaded_entries/3 raises while an entry is still uploading.
  defp consume_torrent(socket) do
    case Phoenix.LiveView.uploaded_entries(socket, @upload) do
      {[_ | _], []} ->
        socket
        |> consume_uploaded_entries(@upload, fn %{path: path}, entry ->
          {:ok, ManualRelease.from_torrent_file(File.read!(path), entry.client_name)}
        end)
        |> List.first()

      _ ->
        {:error, :no_file}
    end
  end

  defp grab_parsed_torrent({:ok, result, body}, socket),
    do: start_grab(socket, result, torrent_file: body)

  defp grab_parsed_torrent({:error, reason}, socket),
    do: {:noreply, put_error(socket, torrent_error(reason))}

  defp torrent_error(:too_large), do: gettext("That torrent file is too large")
  defp torrent_error(:invalid_torrent), do: gettext("That file is not a valid .torrent file")
  defp torrent_error(:no_file), do: gettext("Choose a .torrent file first")

  @doc """
  Records the outcome of a grab broadcast when it is the panel's own grab;
  any other download id leaves the socket untouched.
  """
  def track_outcome(socket, download_id, status, reason) do
    case socket.assigns[:manual_add] do
      %ManualAdd{download_id: ^download_id} when not is_nil(download_id) ->
        update_state(socket, &%{&1 | status: status, reason: reason})

      _ ->
        socket
    end
  end

  @doc "Collapses the panel, clears its state and drops a pending upload."
  def reset(socket) do
    socket =
      case socket.assigns[:uploads] do
        %{@upload => %{entries: entries}} ->
          Enum.reduce(entries, socket, &cancel_upload(&2, @upload, &1.ref))

        _ ->
          socket
      end

    assign(socket, :manual_add, %ManualAdd{})
  end

  defp start_grab(socket, result, extra_opts) do
    case SearchEvents.grab_release(result, socket, extra_opts) do
      {:ok, download} ->
        socket =
          update_state(
            socket,
            &%{
              &1
              | magnet: "",
                error: nil,
                download_id: download.id,
                title: result.title,
                status: :grabbing,
                reason: nil
            }
          )

        {:noreply, SearchEvents.maybe_close_after_grab(socket, result.title)}

      {:error, _reason} ->
        {:noreply,
         put_error(
           socket,
           gettext("Could not start download for \"%{title}\"", title: result.title)
         )}
    end
  end

  defp put_error(socket, message), do: update_state(socket, &%{&1 | error: message})

  defp update_state(socket, fun), do: assign(socket, :manual_add, fun.(socket.assigns.manual_add))
end
