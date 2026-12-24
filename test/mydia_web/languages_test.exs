defmodule MydiaWeb.LanguagesTest do
  use ExUnit.Case, async: true

  alias MydiaWeb.Languages

  test "name/1 returns the display name for a known code" do
    assert Languages.name("pt") == "Portuguese"
    assert Languages.name("en") == "English"
  end

  test "name/1 falls back to the raw code for an unknown one" do
    assert Languages.name("xx") == "xx"
  end

  test "all/0 pairs every code with a non-empty display name" do
    for {code, name} <- Languages.all() do
      assert is_binary(code) and byte_size(code) == 2
      assert is_binary(name) and name != ""
    end
  end
end
