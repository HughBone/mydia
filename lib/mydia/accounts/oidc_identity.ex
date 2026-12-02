defmodule Mydia.Accounts.OidcIdentity do
  @moduledoc """
  The OIDC identity on a user: signing in with SSO, linking it to an existing
  account and unlinking it. Call these through `Mydia.Accounts`, which
  delegates here.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Mydia.Accounts
  alias Mydia.Accounts.User
  alias Mydia.Repo

  @doc """
  Finds, links or creates the user for an OIDC sign-in and refreshes it from
  the claims. See `Mydia.Accounts.upsert_user_from_oidc/3`.
  """
  def upsert(oidc_sub, oidc_issuer, attrs) do
    case Accounts.get_user_by_oidc(oidc_sub, oidc_issuer) do
      nil -> insert_oidc_user(oidc_sub, oidc_issuer, attrs)
      user -> update_from_oidc_claims(user, attrs)
    end
  end

  @doc """
  Attaches an OIDC identity to an existing account.

  Accounts are never merged: an identity already on another user is refused
  with `:identity_taken`, and an account that already has an identity with
  `:already_linked`. The second check is made against the database, not the
  struct, so two sign-ins racing to link the same account cannot overwrite
  each other's identity.
  """
  def link(%User{oidc_sub: sub}, _oidc_sub, _oidc_issuer) when not is_nil(sub),
    do: {:error, :already_linked}

  def link(%User{} = user, oidc_sub, oidc_issuer) do
    case Accounts.get_user_by_oidc(oidc_sub, oidc_issuer) do
      %User{id: id} when id != user.id -> {:error, :identity_taken}
      _ -> claim_oidc_identity(user, oidc_sub, oidc_issuer)
    end
  end

  # The conditional UPDATE is the compare-and-set: it matches only while the
  # row has no identity, and it holds the row (Postgres) or the database
  # (SQLite) until commit, so a racing link waits and then matches nothing.
  # The identity itself is written through the changeset so a unique
  # violation on oidc_sub comes back as a changeset error on both adapters,
  # where update_all would raise the driver's own exception.
  defp claim_oidc_identity(user, oidc_sub, oidc_issuer) do
    unlinked = from(u in User, where: u.id == ^user.id and is_nil(u.oidc_sub))
    now = DateTime.utc_now(:second)

    Repo.transaction(fn ->
      with {1, _} <- Repo.update_all(unlinked, set: [updated_at: now]),
           {:ok, linked} <-
             user |> User.oidc_link_changeset(oidc_sub, oidc_issuer) |> Repo.update() do
        linked
      else
        {0, _} -> Repo.rollback(:already_linked)
        {:error, %Ecto.Changeset{}} -> Repo.rollback(:identity_taken)
      end
    end)
    |> case do
      {:ok, linked} ->
        Logger.info("Linked OIDC identity to user #{linked.id} (issuer: #{oidc_issuer})")
        {:ok, linked}

      error ->
        error
    end
  end

  @doc """
  Detaches the OIDC identity, unless that would leave no way to sign in.

  Refusals carry the reason from `unlink_blocker/1`.
  """
  def unlink(%User{} = user) do
    case unlink_blocker(user) do
      nil ->
        with {:ok, unlinked} <- user |> User.oidc_link_changeset(nil, nil) |> Repo.update() do
          Logger.info("Unlinked OIDC identity from user #{unlinked.id}")
          {:ok, unlinked}
        end

      reason ->
        {:error, reason}
    end
  end

  @doc """
  Why the account cannot unlink SSO, or `nil` when it can.

    * `:not_linked` - there is no identity to unlink.
    * `:local_auth_disabled` - local sign-in is off on this server, so SSO is
      the only way in for everyone.
    * `:no_local_credential` - the account has neither a password nor a
      passkey, so unlinking would leave it with no way to sign in.
  """
  @spec unlink_blocker(User.t()) ::
          nil | :not_linked | :local_auth_disabled | :no_local_credential
  def unlink_blocker(%User{oidc_sub: nil}), do: :not_linked

  def unlink_blocker(%User{} = user) do
    cond do
      not Mydia.Config.get().auth.local_enabled -> :local_auth_disabled
      Accounts.password_user?(user) or Accounts.has_passkeys?(user) -> nil
      true -> :no_local_credential
    end
  end

  @doc """
  True when the account is linked and keeps a local way to sign in after
  unlinking: local auth is enabled and it has a password or a passkey.
  """
  def can_unlink?(%User{} = user), do: unlink_blocker(user) == nil

  @doc """
  How the account signs in: `:local`, `:oidc` (SSO only) or
  `:local_and_oidc` (a local password with SSO linked).
  """
  @spec auth_method(User.t()) :: :local | :oidc | :local_and_oidc
  def auth_method(%User{} = user) do
    case {Accounts.password_user?(user), Accounts.oidc_user?(user)} do
      {true, true} -> :local_and_oidc
      {false, true} -> :oidc
      _local -> :local
    end
  end

  @doc """
  Plain-English `auth_method/1` label for command-line output. The web UI
  translates `auth_method/1` itself.
  """
  def auth_method_label(%User{} = user) do
    case auth_method(user) do
      :local_and_oidc -> "Local + SSO"
      :oidc -> "OIDC"
      :local -> "Local"
    end
  end

  # Existing user: refresh claims but preserve role. Role is only changed by
  # an admin, never by an OIDC login.
  defp update_from_oidc_claims(user, attrs) do
    user
    |> User.oidc_changeset(Map.delete(attrs, :role))
    |> Repo.update()
  end

  defp insert_oidc_user(oidc_sub, oidc_issuer, attrs) do
    attrs_with_oidc = Map.merge(attrs, %{oidc_sub: oidc_sub, oidc_issuer: oidc_issuer})

    final_attrs =
      if Accounts.admin_exists?() do
        attrs_with_oidc
      else
        Logger.info("Auto-promoting first OIDC user to admin (issuer: #{oidc_issuer})")
        Map.put(attrs_with_oidc, :role, "admin")
      end

    %User{}
    |> User.oidc_changeset(final_attrs)
    |> Repo.insert()
  end
end
