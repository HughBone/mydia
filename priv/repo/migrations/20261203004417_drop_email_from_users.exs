defmodule Mydia.Repo.Migrations.DropEmailFromUsers do
  @moduledoc """
  Accounts no longer carry an email address. Nothing sent mail, sign-in is by
  username or SSO, and the only behaviour keyed on it (linking an SSO sign-in
  to a local account by matching email) went with it, so its
  `auth.oidc_link_by_email` setting row goes too.

  SQLite refuses to drop an indexed column, so the unique index goes first on
  both adapters.
  """
  use Ecto.Migration

  def up do
    drop_if_exists unique_index(:users, [:email])

    alter table(:users) do
      remove :email
    end

    execute "DELETE FROM config_settings WHERE key = 'auth.oidc_link_by_email'"
  end

  def down do
    alter table(:users) do
      add :email, :text
    end

    create_if_not_exists unique_index(:users, [:email])
  end
end
