defmodule MydiaWeb.AdminNav.Page do
  @moduledoc """
  One admin page in `MydiaWeb.AdminNav`.

  The translated label and description come from `MydiaWeb.AdminNav.page_label/1`
  and `page_description/1`.
  """

  @type hub :: :configuration | :administration | :system

  @type t :: %__MODULE__{
          key: atom(),
          hub: hub(),
          icon: String.t(),
          path: String.t()
        }

  @enforce_keys [:key, :hub, :icon, :path]
  defstruct [:key, :hub, :icon, :path]
end
