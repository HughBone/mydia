defmodule Mydia.Library.FolderBrowser.Entry do
  @moduledoc "One video file in a `Mydia.Library.FolderBrowser` listing."
  @enforce_keys [:name, :relative_path, :size, :status]
  defstruct [:name, :relative_path, :size, :status, :candidate_id]

  @type t :: %__MODULE__{
          name: String.t(),
          relative_path: String.t(),
          size: non_neg_integer(),
          status: :attachable | :owned | :busy | :unscanned,
          candidate_id: term() | nil
        }
end
