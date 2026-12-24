defmodule MydiaWeb.AdminSettingsLive.LanguageSettingsTest do
  use Mydia.DataCase, async: false

  alias MydiaWeb.AdminSettingsLive.LanguageSettings

  test "saving the download audio choice writes only that key" do
    {:ok, written} =
      LanguageSettings.save(
        %{
          "_target" => ["download_audio_language"],
          "download_audio_language" => "de",
          "metadata_language" => "fr"
        },
        nil
      )

    assert written == ["downloads.audio_language"]
  end
end
