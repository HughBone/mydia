defmodule MydiaWeb.MediaAccess do
  @moduledoc """
  Web-facing entry to `Mydia.Media.FileAccess`.

  `authorize_media_file_for_scope/2` answers exactly as
  `Mydia.Media.FileAccess.authorize/2`, including the missing-scope report.
  """

  alias Mydia.Accounts.Scope
  alias Mydia.Library.MediaFile
  alias Mydia.Media.FileAccess

  @spec authorize_media_file_for_scope(Scope.t() | nil, MediaFile.t()) :: :ok | :denied
  def authorize_media_file_for_scope(scope, %MediaFile{} = file),
    do: FileAccess.authorize(scope, file)
end
