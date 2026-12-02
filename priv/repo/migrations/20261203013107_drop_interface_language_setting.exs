defmodule Mydia.Repo.Migrations.DropInterfaceLanguageSetting do
  @moduledoc """
  Removes the `ui.default_locale` config_settings row. The UI is English only
  now, so the setting is gone; a leftover row would otherwise be reported to
  admins as a setting that names an unknown key.
  """
  use Ecto.Migration

  def up do
    execute "DELETE FROM config_settings WHERE key = 'ui.default_locale'"
  end

  def down, do: :ok
end
