defmodule MydiaWeb.Api.ConfigControllerTest do
  # Not async: tests set global environment variables.
  use MydiaWeb.ConnCase, async: false

  setup do
    {_admin, token} = MydiaWeb.AuthHelpers.create_user_and_token(%{role: "admin"})
    {:ok, token: token}
  end

  describe "PUT /api/v1/config/:key" do
    test "accepts a value with no description", %{conn: conn, token: token} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> put("/api/v1/config/media.auto_search_on_add", %{"value" => "false"})

      assert json_response(conn, 200)
    end
  end

  describe "auth settings set by environment variable" do
    setup %{conn: conn, token: token} do
      originals = Map.new(~w(OIDC_LINK_BY_EMAIL OIDC_SCOPES), &{&1, System.get_env(&1)})

      on_exit(fn ->
        Enum.each(originals, fn
          {name, nil} -> System.delete_env(name)
          {name, value} -> System.put_env(name, value)
        end)
      end)

      %{conn: put_req_header(conn, "authorization", "Bearer #{token}")}
    end

    for {key, env, value} <- [
          {"auth.oidc_link_by_email", "OIDC_LINK_BY_EMAIL", "true"},
          {"auth.oidc_scopes", "OIDC_SCOPES", "openid email"}
        ] do
      test "#{key} reports #{env} as its source and refuses UI edits", %{conn: conn} do
        System.put_env(unquote(env), unquote(value))

        assert %{"data" => %{"source" => "environment_variable"}} =
                 conn |> get("/api/v1/config/#{unquote(key)}") |> json_response(200)

        assert conn
               |> put("/api/v1/config/#{unquote(key)}", %{"value" => "x"})
               |> json_response(403)
      end
    end
  end

  describe "config_key_to_env_var/1" do
    # Every built-in torrent key resolves to its variable, so an env-set one
    # reports source environment_variable and update/delete refuse it.
    test "maps every built_in_torrent key to its schema variable" do
      for {field, env} <- Mydia.Config.Schema.BuiltInTorrent.env_vars() do
        assert MydiaWeb.Api.ConfigController.config_key_to_env_var("built_in_torrent.#{field}") ==
                 env
      end

      assert MydiaWeb.Api.ConfigController.config_key_to_env_var("server.port") == "PORT"
      assert MydiaWeb.Api.ConfigController.config_key_to_env_var("built_in_torrent.nope") == nil
    end
  end
end
