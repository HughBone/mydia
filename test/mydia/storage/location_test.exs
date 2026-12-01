defmodule Mydia.Storage.LocationTest do
  use ExUnit.Case, async: true

  alias Mydia.Storage.Location

  test "child/2 narrows a location to a subdirectory" do
    local = Location.local("/media/movies")
    assert Location.child(local, ".") == local

    assert %{root: "/media/movies/Film", uri: "/media/movies/Film"} =
             Location.child(local, "Film")
  end
end
