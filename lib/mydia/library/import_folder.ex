defmodule Mydia.Library.ImportFolder do
  @moduledoc "Directory boundaries shared by import discovery, matching and inbox queries."
  import Ecto.Query
  alias Mydia.Library.TrashStore

  def resolve(root, nil), do: {:ok, root}

  def resolve(root, folder) do
    folder |> String.split("/") |> Enum.reduce_while({:ok, root}, &descend/2)
  end

  defp descend(part, {:ok, parent}) do
    path = Path.join(parent, part)

    if part not in ["", ".", "..", TrashStore.dir_name()] and
         not String.contains?(part, ["\\", "\0"]) and
         match?({:ok, %File.Stat{type: :directory}}, File.lstat(path)) do
      {:cont, {:ok, path}}
    else
      {:halt, {:error, :invalid_import_folder}}
    end
  end

  def restrict(query, nil), do: query

  def restrict(query, folder) do
    prefix = folder <> "/"

    where(
      query,
      [c],
      fragment("substr(?, 1, length(?)) = ?", c.relative_path, type(^prefix, :string), ^prefix)
    )
  end
end
