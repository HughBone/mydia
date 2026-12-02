defmodule Mydia.Indexers.Structs.SelectableIndexer do
  @moduledoc """
  An enabled indexer config offered when choosing a library's indexers.

  `config_id` is the Mydia indexer config id. For a Prowlarr config,
  `prowlarr_indexers` lists the indexers behind it that the config searches
  (`%{id: integer, name: String.t, protocol: String.t}`, Prowlarr's own ids),
  and `error` says why they could not be listed. Other types search as one
  feed and leave both nil.
  """

  @enforce_keys [:config_id, :name, :type]
  defstruct [:config_id, :name, :type, :prowlarr_indexers, :error]

  @type t :: %__MODULE__{
          config_id: String.t(),
          name: String.t(),
          type: atom(),
          prowlarr_indexers: [map()] | nil,
          error: String.t() | nil
        }
end
