defmodule MydiaWeb.MediaLive.Show.ManualAdd do
  @moduledoc """
  State of the manual search dialog's "Add your own" panel, where the user
  pastes a magnet link or uploads a `.torrent` file instead of picking an
  indexer result.

    * `:open?` - whether the panel is expanded
    * `:tab` - `:magnet` or `:file`
    * `:magnet` - the magnet field's current text, kept across re-renders
    * `:error` - a validation error for the current tab, or `nil`
    * `:download_id`, `:title` - the last grab started from the panel
    * `:status` - that grab's progress: `:grabbing`, `:sent`, `:failed` or
      `:duplicate` (`nil` before the first grab)
    * `:reason` - why it failed, when `:status` is `:failed`
  """

  @type tab :: :magnet | :file
  @type status :: :grabbing | :sent | :failed | :duplicate | nil

  @type t :: %__MODULE__{
          open?: boolean(),
          tab: tab(),
          magnet: String.t(),
          error: String.t() | nil,
          download_id: String.t() | nil,
          title: String.t() | nil,
          status: status(),
          reason: String.t() | nil
        }

  defstruct open?: false,
            tab: :magnet,
            magnet: "",
            error: nil,
            download_id: nil,
            title: nil,
            status: nil,
            reason: nil
end
