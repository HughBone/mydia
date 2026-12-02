defmodule Mydia.Accounts.OidcUsernameTest do
  use Mydia.DataCase, async: true

  import Mydia.AccountsFixtures

  alias Mydia.Accounts

  defp upsert(attrs, sub \\ nil) do
    sub = sub || "sub-#{System.unique_integer([:positive])}"
    {:ok, user} = Accounts.upsert_user_from_oidc(sub, "https://issuer.example.test", attrs)
    user
  end

  setup do
    # An admin has to exist first, or upsert_user_from_oidc/3 promotes the
    # account under test to admin and the role assertions read oddly.
    admin_user_fixture(%{username: "installer"})
    :ok
  end

  test "a new SSO account is named from the IdP claim" do
    user = upsert(%{preferred_username: "tonix", role: "user"})

    assert user.username == "tonix"
    assert user.username_source == "idp"
  end

  test "a new SSO account with no claim is named from its sub" do
    user = upsert(%{role: "user"}, "abcdef1234567890")

    assert user.username == "oidc-abcdef12"
    assert user.username_source == "sub"
  end

  test "a later login upgrades a sub-derived name to the IdP claim" do
    sub = "sub-upgrade"
    first = upsert(%{role: "user"}, sub)
    assert first.username == "oidc-sub-upgr"

    second = upsert(%{preferred_username: "tonix"}, sub)

    assert second.username == "tonix"
    assert second.username_source == "idp"
  end

  test "a later login never downgrades the name" do
    sub = "sub-downgrade"
    first = upsert(%{preferred_username: "tonix"}, sub)
    assert first.username == "tonix"

    second = upsert(%{display_name: "Robin"}, sub)

    assert second.username == "tonix"
    assert second.username_source == "idp"
  end

  test "a colliding claim suffixes rather than failing the sign-in" do
    user_fixture(%{username: "tonix"})

    user = upsert(%{preferred_username: "tonix", role: "user"})

    assert user.username == "tonix-2"
    assert user.username_source == "idp"
  end

  test "an SSO login never lands on a case-variant of an existing local username" do
    local = user_fixture(%{username: "Tonix"})

    sso = upsert(%{preferred_username: "tonix", role: "user"})

    assert sso.username == "tonix-2"
    refute String.downcase(sso.username) == String.downcase(local.username)
  end

  test "a locally chosen name is never overwritten by a login" do
    sub = "sub-local"
    first = upsert(%{role: "user"}, sub)

    {:ok, renamed} =
      first
      |> Mydia.Accounts.User.username_changeset(%{username: "chosen-by-hand"})
      |> Ecto.Changeset.put_change(:username_source, nil)
      |> Mydia.Repo.update()

    assert renamed.username_source == nil

    second = upsert(%{preferred_username: "tonix"}, sub)

    assert second.username == "chosen-by-hand"
  end
end
