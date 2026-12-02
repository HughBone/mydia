defmodule Mydia.Library.FolderBrowser.Listing do
  @moduledoc "The contents of one folder in a `Mydia.Library.FolderBrowser`."
  @enforce_keys [:library_path, :dir]
  defstruct [:library_path, :dir, folders: [], files: [], error: nil]

  @type t :: %__MODULE__{
          library_path: Mydia.Settings.LibraryPath.t(),
          dir: String.t(),
          folders: [String.t()],
          files: [Mydia.Library.FolderBrowser.Entry.t()],
          error: Mydia.Storage.Error.t() | nil
        }
end
