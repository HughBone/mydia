defmodule MydiaWeb.AdminIndexersLive.ErrorMessages do
  @moduledoc """
  Operator-facing text for errors raised by the Indexers page: FlareSolverr
  transport failures.
  """

  # Transport reasons are usually atoms (:econnrefused, :timeout) but can be
  # tuples, such as a TLS alert, which string interpolation cannot render.
  @spec format_transport_reason(term()) :: String.t()
  def format_transport_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  def format_transport_reason(reason), do: inspect(reason)
end
