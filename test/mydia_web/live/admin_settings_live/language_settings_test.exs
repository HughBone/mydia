defmodule MydiaWeb.AdminSettingsLive.LanguageSettingsTest do
  use Mydia.DataCase, async: false

  alias MydiaWeb.AdminSettingsLive.LanguageSettings

  test "current/0 reports the subtitle key" do
    assert Map.has_key?(LanguageSettings.current(), "downloads.subtitle_language")
  end

  test "saving the acquisition chips writes only the acquisition key" do
    {:ok, written} =
      LanguageSettings.save(
        %{"_target" => ["subtitle_language"], "subtitle_language" => ["de"]},
        nil
      )

    assert written == ["downloads.subtitle_language"]
  end

  test "clearing the acquisition chips is a no-op, since subtitle search needs a language" do
    assert {:ok, []} =
             LanguageSettings.save(
               %{"_target" => ["subtitle_language"], "subtitle_language" => [""]},
               nil
             )

    assert Mydia.Settings.get_config_setting_by_key("downloads.subtitle_language") == nil
  end
end
