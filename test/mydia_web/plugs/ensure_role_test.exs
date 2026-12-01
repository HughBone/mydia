defmodule MydiaWeb.Plugs.EnsureRoleTest do
  use MydiaWeb.ConnCase, async: true

  alias Mydia.Auth.Guardian
  alias MydiaWeb.Plugs.EnsureRole

  # EnsureRole's JSON-vs-HTML error branch keys off conn.path_info starting
  # with "api" (see MydiaWeb.Plugs.EnsureRole.get_format/1). A bare test conn
  # has empty path_info, which would route a denial through put_flash/redirect
  # instead -- fine functionally, but put_flash raises unless flash has been
  # fetched. Every real caller of :require_admin in the router is under
  # "/api/..." or "/admin/..."; this matches the API shape, which is also
  # what T-108's actual sink (/api/v1/config) uses.
  defp call(conn, required_roles) do
    conn
    |> Map.put(:path_info, ["api", "v1", "config"])
    |> EnsureRole.call(EnsureRole.init(required_roles))
  end

  describe "call/2 with a real session/API-key resource" do
    test "allows an admin through :admin", %{conn: conn} do
      admin = create_admin_user()
      conn = conn |> Guardian.Plug.put_current_resource(admin) |> call(:admin)

      refute conn.halted
    end

    test "rejects a plain user from :admin", %{conn: conn} do
      user = create_test_user()
      conn = conn |> Guardian.Plug.put_current_resource(user) |> call(:admin)

      assert conn.halted
      assert conn.status == 403
    end
  end
end
