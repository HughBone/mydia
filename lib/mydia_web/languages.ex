defmodule MydiaWeb.Languages do
  @moduledoc """
  Display names for the ISO 639-1 language codes the UI offers.

  This is presentation data rather than domain data: providers and the metadata
  relay all speak raw codes, and the only consumers of the names are web
  surfaces (Discover's language filter and the Admin Settings language pickers).
  """

  @all [
    {"en", "English"},
    {"ja", "Japanese"},
    {"ko", "Korean"},
    {"es", "Spanish"},
    {"fr", "French"},
    {"de", "German"},
    {"it", "Italian"},
    {"pt", "Portuguese"},
    {"zh", "Chinese"},
    {"hi", "Hindi"},
    {"ru", "Russian"},
    {"ar", "Arabic"},
    {"th", "Thai"},
    {"tr", "Turkish"},
    {"pl", "Polish"},
    {"nl", "Dutch"},
    {"sv", "Swedish"},
    {"da", "Danish"},
    {"no", "Norwegian"},
    {"fi", "Finnish"}
  ]

  @names Map.new(@all)

  @doc "Every offered language as `{code, display_name}`, in menu order."
  @spec all() :: [{String.t(), String.t()}]
  def all, do: @all

  @doc "Display name for a code, falling back to the code itself when unknown."
  @spec name(String.t()) :: String.t()
  def name(code), do: Map.get(@names, code, code)
end
