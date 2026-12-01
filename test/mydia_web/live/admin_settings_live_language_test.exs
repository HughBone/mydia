defmodule MydiaWeb.AdminSettingsLive.LanguageTest do
  # Saving reloads the cached runtime config, which is global, so this module
  # must be sync and restore it.
  use MydiaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mydia.AccountsFixtures

  alias Mydia.Settings

  setup %{conn: conn} do
    start_supervised!(Mydia.Indexers.Health)
    original_config = Application.get_env(:mydia, :runtime_config)

    on_exit(fn ->
      if original_config do
        Application.put_env(:mydia, :runtime_config, original_config)
      else
        Application.delete_env(:mydia, :runtime_config)
      end
    end)

    %{conn: log_in_user(conn, admin_user_fixture())}
  end

  defp change(view, params) do
    view |> element("#language-settings-form") |> render_change(params)
  end

  describe "interface language" do
    test "lists available locales and saves the instance default", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      assert has_element?(view, "#language-ui-language option[value='es']")

      html = change(view, %{"ui_language" => "es"})

      assert html =~ "Setting updated successfully"
      setting = Settings.get_config_setting_by_key("ui.default_locale")
      assert setting.value == "es"
      assert setting.category == :ui
      assert Mydia.Config.get().ui.default_locale == "es"
      assert Mydia.Locale.instance_default() == "es"
    end

    test "an unavailable locale is rejected without a write", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      html = change(view, %{"ui_language" => "xx"})

      assert html =~ "Invalid value for ui.default_locale"
      assert Settings.get_config_setting_by_key("ui.default_locale") == nil
    end
  end

  describe "download audio" do
    test "saves its row and applies without a restart", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      html = change(view, %{"download_audio_language" => "ja"})

      assert html =~ "Setting updated successfully"
      setting = Settings.get_config_setting_by_key("downloads.audio_language")
      assert setting.value == "ja"
      assert setting.category == :downloads
      assert Mydia.Config.get().downloads.audio_language == "ja"
    end

    test "resubmitting the value on screen writes nothing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{"download_audio_language" => "original", "metadata_language" => "en-US"})

      assert Settings.get_config_setting_by_key("downloads.audio_language") == nil
      assert Settings.get_config_setting_by_key("metadata.language") == nil
    end

    test "an unknown code is rejected without a write", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      html = change(view, %{"download_audio_language" => "xx"})

      assert html =~ "Invalid value for downloads.audio_language"
      assert Settings.get_config_setting_by_key("downloads.audio_language") == nil
    end

    test "is read-only when DOWNLOAD_AUDIO_LANGUAGE is set", %{conn: conn} do
      original = System.get_env("DOWNLOAD_AUDIO_LANGUAGE")
      System.put_env("DOWNLOAD_AUDIO_LANGUAGE", "ja")

      on_exit(fn ->
        if original do
          System.put_env("DOWNLOAD_AUDIO_LANGUAGE", original)
        else
          System.delete_env("DOWNLOAD_AUDIO_LANGUAGE")
        end
      end)

      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      assert has_element?(view, "#language-download-audio[disabled]")
    end

    test "a change only saves the field that fired it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{
        "_target" => ["download_audio_language"],
        "download_audio_language" => "ja",
        "metadata_language" => "de"
      })

      assert Settings.get_config_setting_by_key("downloads.audio_language").value == "ja"
      assert Settings.get_config_setting_by_key("metadata.language") == nil
    end

    test "a save that fails writes nothing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      html = change(view, %{"download_audio_language" => "ja", "metadata_language" => "d"})

      assert Settings.get_config_setting_by_key("downloads.audio_language") == nil
      assert Settings.get_config_setting_by_key("metadata.language") == nil
      assert html =~ "Invalid value for metadata.language"
    end
  end

  describe "metadata language" do
    test "lives in the Language section, not a Metadata section", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      assert has_element?(view, "#language-metadata-language")
      refute has_element?(view, "input[phx-value-key='metadata.language']")
    end

    test "saves a new locale", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{"metadata_language" => "de-DE"})

      assert Settings.get_config_setting_by_key("metadata.language").value == "de-DE"
      assert Mydia.Config.get().metadata.language == "de-DE"
    end

    test "rejects a locale the config would refuse", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{"metadata_language" => "d"})

      assert Settings.get_config_setting_by_key("metadata.language") == nil
    end

    test "rejects a value that is not a language tag", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      html = change(view, %{"metadata_language" => "not-a-tag!"})

      assert html =~ "Invalid value for metadata.language"
      assert Settings.get_config_setting_by_key("metadata.language") == nil
    end

    test "accepts a language tag with script and region subtags", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{"metadata_language" => "zh-Hant-TW"})

      assert Settings.get_config_setting_by_key("metadata.language").value == "zh-Hant-TW"
    end
  end

  describe "subtitle languages" do
    test "the subtitle row names the key it edits", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      assert view |> element("#language-row-subtitles") |> render() =~
               "downloads.subtitle_language"
    end

    test "checked chips save as a list", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{"subtitle_language" => ["en", "es"]})

      setting = Settings.get_config_setting_by_key("downloads.subtitle_language")
      assert setting.value == "en,es"
      assert Mydia.Config.get().downloads.subtitle_language == ["en", "es"]
    end

    test "More languages adds one", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{"subtitle_language" => ["en"], "subtitle_language_add" => "th"})

      assert Settings.get_config_setting_by_key("downloads.subtitle_language").value == "en,th"
      assert has_element?(view, "#language-subtitle_language-th[checked]")
    end

    test "the last checked chip cannot be unchecked", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      assert has_element?(view, "#language-subtitle_language-en[disabled][checked]")
    end

    test "an unrelated change never reorders a configured list", %{conn: conn} do
      {:ok, _} =
        Settings.upsert_config_setting(%{
          key: "downloads.subtitle_language",
          value: "es,en",
          category: :downloads
        })

      {:ok, _} = Mydia.Config.Loader.reload()
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      # Chips submit in display order (en before es), not preference order.
      change(view, %{"download_audio_language" => "ja", "subtitle_language" => ["en", "es"]})

      assert Settings.get_config_setting_by_key("downloads.subtitle_language").value == "es,en"
      assert Settings.get_config_setting_by_key("downloads.audio_language").value == "ja"
    end

    test "adding from More languages saves when it is the target", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{
        "_target" => ["subtitle_language_add"],
        "subtitle_language" => ["en"],
        "subtitle_language_add" => "th"
      })

      assert Settings.get_config_setting_by_key("downloads.subtitle_language").value == "en,th"
    end

    test "unchecking a chip saves", %{conn: conn} do
      {:ok, _} =
        Settings.upsert_config_setting(%{
          key: "downloads.subtitle_language",
          value: "en,es",
          category: :downloads
        })

      {:ok, _} = Mydia.Config.Loader.reload()
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      change(view, %{"_target" => ["subtitle_language"], "subtitle_language" => ["es"]})

      assert Settings.get_config_setting_by_key("downloads.subtitle_language").value == "es"
    end

    test "an unknown code is rejected without a write", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      html = change(view, %{"subtitle_language" => ["en", "xx"]})

      assert html =~ "Invalid value for downloads.subtitle_language"
      assert Settings.get_config_setting_by_key("downloads.subtitle_language") == nil
    end

    test "DOWNLOAD_SUBTITLE_LANGUAGE locks the acquisition row", %{conn: conn} do
      System.put_env("DOWNLOAD_SUBTITLE_LANGUAGE", "en")

      on_exit(fn -> System.delete_env("DOWNLOAD_SUBTITLE_LANGUAGE") end)

      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      assert has_element?(view, "#language-subtitle_language-es[disabled]")
    end

    test "the legacy SUBTITLE_LANGUAGE still locks the acquisition row", %{conn: conn} do
      System.put_env("SUBTITLE_LANGUAGE", "en")

      on_exit(fn -> System.delete_env("SUBTITLE_LANGUAGE") end)

      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      assert has_element?(view, "#language-subtitle_language-es[disabled]")
    end
  end
end
