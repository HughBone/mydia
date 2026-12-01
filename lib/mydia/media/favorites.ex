defmodule Mydia.Media.Favorites do
  @moduledoc """
  Favorite checks and toggling for media items, delegated to the Collections context.
  """

  import Ecto.Query, warn: false
  alias Mydia.Repo
  alias Mydia.Accounts.Scope
  alias Mydia.Media.{MediaItem, Restrictions}

  ## Favorites (delegated to Collections context)
  ##
  ## These functions now delegate to the Collections context which uses the
  ## unified collection system. The user_favorites table is deprecated.

  @doc """
  Checks if a media item is favorited by a user.

  Delegates to Collections.is_favorite?/3.

  ## Examples

      iex> is_favorite?(scope, user_id, media_item_id)
      true

      iex> is_favorite?(scope, user_id, non_favorited_media_item_id)
      false

  """
  @spec is_favorite?(Scope.t(), binary(), binary()) :: boolean()
  def is_favorite?(%Scope{} = scope, user_id, media_item_id) do
    visible? =
      MediaItem
      |> Restrictions.apply(scope)
      |> where([m], m.id == ^media_item_id)
      |> Repo.exists?()

    if visible? do
      # `user_id` is the favorites owner, which may not be `scope.user` (a
      # caller could in principle check a different user's status), so the
      # owner's own restrictions govern the Collections-level check rather
      # than reusing `scope` as-is.
      user = Mydia.Accounts.get_user!(user_id)
      Mydia.Collections.is_favorite?(Scope.for_user(user), media_item_id)
    else
      false
    end
  end

  @doc """
  Toggles favorite status for a media item.

  Delegates to Collections.toggle_favorite/2.

  Returns {:ok, :added} or {:ok, :removed} on success.

  ## Examples

      iex> toggle_favorite(user_id, media_item_id)
      {:ok, :added}

      iex> toggle_favorite(user_id, media_item_id)
      {:ok, :removed}

  """
  @spec toggle_favorite(binary(), binary()) :: {:ok, :added | :removed} | {:error, term()}
  def toggle_favorite(user_id, media_item_id) do
    user = Mydia.Accounts.get_user!(user_id)
    Mydia.Collections.toggle_favorite(user, media_item_id)
  end
end
