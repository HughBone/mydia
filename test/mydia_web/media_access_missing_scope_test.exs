defmodule MydiaWeb.MediaAccessMissingScopeTest do
  use Mydia.DataCase, async: true

  import Mydia.MediaFixtures

  alias Mydia.Accounts.Scope
  alias MydiaWeb.MediaAccess
  alias MydiaWeb.MissingScopeProbe

  setup do
    MissingScopeProbe.attach()
  end

  test "a nil scope is denied and the gap is reported" do
    file = media_file_fixture()

    assert :denied = MediaAccess.authorize_media_file_for_scope(nil, file)
    assert_received {:missing_scope, %{stacktrace: [_ | _]}}
  end

  test "an unrestricted scope is allowed and nothing is reported" do
    file = media_file_fixture()

    assert :ok = MediaAccess.authorize_media_file_for_scope(Scope.unrestricted(), file)
    refute_received {:missing_scope, _}
  end
end
