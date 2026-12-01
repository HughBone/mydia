defmodule MydiaWeb.AdminIndexersLive.Messages do
  @moduledoc """
  Flash text for the Indexers page, kept out of `AdminIndexersLive.Index` so
  that large module does not grow with its translations.
  """

  use Gettext, backend: MydiaWeb.Gettext

  @spec runtime_indexer_read_only() :: String.t()
  def runtime_indexer_read_only do
    gettext(
      "Cannot delete runtime-configured indexer. This indexer is configured via environment variables and is read-only in the UI."
    )
  end
end
