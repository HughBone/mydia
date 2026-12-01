defmodule Mydia.Storage.Location do
  @moduledoc """
  A parsed library root: a local directory. `uri` is the library path string
  exactly as stored.
  """

  @enforce_keys [:kind, :uri]
  defstruct [:kind, :uri, :root]

  @type t :: %__MODULE__{
          kind: :local,
          uri: String.t(),
          root: String.t() | nil
        }

  @spec local(String.t()) :: t()
  def local(root) when is_binary(root), do: %__MODULE__{kind: :local, uri: root, root: root}

  @doc "The same location narrowed to `rel_dir` (a directory relative to it)."
  @spec child(t(), String.t()) :: t()
  def child(%__MODULE__{} = loc, rel_dir) when rel_dir in ["", ".", "/"], do: loc

  def child(%__MODULE__{kind: :local, root: root, uri: uri} = loc, rel_dir),
    do: %{loc | root: Path.join(root, rel_dir), uri: Path.join(uri, rel_dir)}
end
