defmodule Mydia.Library.GeneratedMedia do
  @moduledoc """
  Where files Mydia generates itself live: uploaded posters and avatars, served
  under `/generated/` by `MydiaWeb.Endpoint`.

  The base path is configurable via the `:generated_media_path` application env
  key. Defaults to `/data/generated` in production (Docker) or `priv/generated`
  in dev.
  """

  @doc """
  Returns the base path for generated media storage.

  In production (Docker), this defaults to `/data/generated`.
  In development, this defaults to `priv/generated` within the app directory.

  Can be configured via `:mydia, :generated_media_path` application env.
  """
  @spec base_path() :: Path.t()
  def base_path do
    Application.get_env(:mydia, :generated_media_path, default_base_path())
  end

  defp default_base_path do
    # In development, use priv/generated within the app directory
    Path.join([Application.app_dir(:mydia), "priv", "generated"])
  end
end
