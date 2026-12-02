defmodule MydiaWeb.Plugs.ViewModeCookie do
  @moduledoc """
  Copies the browser's `mydia_view_mode` cookie (grid or list) into the
  session, so the Libraries LiveView's first render uses the remembered view.

  Like grid density, the view mode is a per-browser setting shared by every
  library. The `ViewMode` JS hook writes the cookie once the server accepts a
  toggle click. An unknown value is ignored.
  """
  @behaviour Plug

  import Plug.Conn

  @cookie "mydia_view_mode"
  @valid ~w(grid list)

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    conn = fetch_cookies(conn)
    value = conn.cookies[@cookie]
    stored = get_session(conn, :view_mode)

    cond do
      value == stored -> conn
      value in @valid -> put_session(conn, :view_mode, value)
      is_nil(stored) -> conn
      true -> delete_session(conn, :view_mode)
    end
  end
end
