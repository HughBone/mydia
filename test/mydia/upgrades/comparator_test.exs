defmodule Mydia.Upgrades.ComparatorTest do
  use ExUnit.Case, async: true

  alias Mydia.Library.MediaFile
  alias Mydia.Library.Structs.FileMetadata
  alias Mydia.Settings.QualityProfile
  alias Mydia.Upgrades.Comparator

  defp profile(overrides \\ %{}) do
    base = %QualityProfile{
      name: "Test",
      upgrades_allowed: true,
      upgrade_until_score: 85,
      min_upgrade_margin: 5,
      quality_standards: %{
        preferred_resolutions: ["2160p", "1080p"],
        # "h265", not "hevc": Attrs collapses every HEVC spelling onto "h265",
        # matching search_scorer.ex and the shipped profiles. A profile
        # preferring "hevc" would never match a real file.
        preferred_video_codecs: ["h265", "h264"],
        preferred_audio_codecs: ["atmos", "eac3", "aac"],
        preferred_audio_channels: ["7.1", "5.1", "2.0"],
        preferred_sources: ["BluRay", "WEB-DL"],
        hdr_formats: ["dolby_vision", "hdr10"]
      }
    }

    struct!(base, overrides)
  end

  # A real 4K HDR file exactly as Mydia.Library.apply_analysis/2 stores one:
  # resolution lands raw from the analyzer, hdr_format holds Hdr's canonical
  # base atom plus the Dolby Vision columns, and codec and audio_codec go
  # through Mydia.Streaming.Codec first ("HEVC (Main 10)" -> "hevc",
  # "DD+ 5.1" -> "ac3", channels dropped). The analyzer's own audio string
  # survives only in metadata.audio_codec_raw, which is where Attrs reads
  # channels and the E-AC3/Atmos distinction from.
  defp uhd_file do
    %MediaFile{
      resolution: "4K",
      codec: "hevc",
      audio_codec: "ac3",
      metadata: %FileMetadata{audio_codec_raw: "DD+ 5.1"},
      hdr_format: :hdr10,
      dolby_vision_profile: 8,
      dolby_vision_bl_compat_id: 1,
      size: 20 * 1024 * 1024 * 1024,
      analyzed_at: ~U[2026-07-01 00:00:00Z]
    }
  end

  describe "score_file/3" do
    test "scores a real 4K HDR file highly despite the stored codec vocabulary" do
      assert {:ok, score} = Comparator.score_file(uhd_file(), profile(), :movie)
      assert score > 70.0
    end

    test "refuses to score a file with no analyzed_at" do
      file = %MediaFile{uhd_file() | analyzed_at: nil}
      assert {:error, :unscorable} = Comparator.score_file(file, profile(), :movie)
    end

    test "refuses to score against a profile with no quality standards" do
      assert {:error, :unscorable} =
               Comparator.score_file(uhd_file(), profile(%{quality_standards: nil}), :movie)
    end

    # Task 10 review finding 4: the score_file_with_breakdown/3 refactor
    # briefly collapsed the analyzed_at-nil clause into the general one,
    # requiring `%QualityProfile{}` unconditionally. That turned an
    # unanalyzed file scored against a nil profile from a graceful
    # {:error, :unscorable} into a FunctionClauseError — reachable because
    # upgrade?/5 below passes `profile` through to score_file/3 unguarded.
    test "refuses to score a file with no analyzed_at even when the profile is nil, without raising" do
      file = %MediaFile{uhd_file() | analyzed_at: nil}
      assert {:error, :unscorable} = Comparator.score_file(file, nil, :movie)
    end
  end

  describe "score_file_with_breakdown/3" do
    test "returns the same score as score_file/3, plus a per-dimension breakdown" do
      assert {:ok, score} = Comparator.score_file(uhd_file(), profile(), :movie)

      assert {:ok, %{score: ^score, breakdown: breakdown}} =
               Comparator.score_file_with_breakdown(uhd_file(), profile(), :movie)

      assert is_map(breakdown)
      assert Map.has_key?(breakdown, :resolution)
    end

    test "refuses to score a file with no analyzed_at" do
      file = %MediaFile{uhd_file() | analyzed_at: nil}
      assert {:error, :unscorable} = Comparator.score_file_with_breakdown(file, profile(), :movie)
    end

    test "refuses to score against a profile with no quality standards" do
      assert {:error, :unscorable} =
               Comparator.score_file_with_breakdown(
                 uhd_file(),
                 profile(%{quality_standards: nil}),
                 :movie
               )
    end
  end

  describe "clears_margin?/2" do
    # A margin of 0 must mean "any genuine improvement", not "no improvement
    # at all": an exact tie passing would let an identical file replace the
    # current one.
    test "an exact tie does not clear a margin of 0" do
      refute Comparator.clears_margin?(0.0, profile(%{min_upgrade_margin: 0}))
    end

    test "an exact tie does not clear a nil margin" do
      refute Comparator.clears_margin?(0.0, profile(%{min_upgrade_margin: nil}))
    end

    test "a genuine improvement clears a margin of 0" do
      assert Comparator.clears_margin?(0.1, profile(%{min_upgrade_margin: 0}))
    end

    test "a delta below a positive margin does not clear it" do
      refute Comparator.clears_margin?(4.9, profile(%{min_upgrade_margin: 5}))
      assert Comparator.clears_margin?(5.0, profile(%{min_upgrade_margin: 5}))
    end
  end

  describe "HDR signal reaches Comparator" do
    # REGRESSION: Mydia.Quality.Attrs.canonical_hdr/1 guarded on
    # is_binary(value). MediaFile.hdr_format and Quality.hdr_format both
    # store the Hdr module's canonical base atom (:hdr10, :hdr10_plus, :hlg),
    # never a string, so that guard silently returned nil for every real
    # file and release. Every analyzed file scored the same 50.0 fallback on
    # the hdr dimension through this module regardless of its actual HDR
    # status, neutralizing quality_standards.hdr_formats for the entire
    # upgrade sweep.
    test "a Dolby Vision file scores higher on the hdr dimension than an SDR file" do
      p = profile()

      sdr_file = %MediaFile{
        uhd_file()
        | hdr_format: nil,
          dolby_vision_profile: nil,
          dolby_vision_bl_compat_id: nil
      }

      {:ok, %{breakdown: dv_breakdown}} =
        Comparator.score_file_with_breakdown(uhd_file(), p, :movie)

      {:ok, %{breakdown: sdr_breakdown}} =
        Comparator.score_file_with_breakdown(sdr_file, p, :movie)

      assert dv_breakdown.hdr > sdr_breakdown.hdr
    end
  end

  describe "size limits" do
    test "a file outside the profile's size range scores 0" do
      standards =
        Map.merge(profile().quality_standards, %{
          movie_min_size_mb: 2048,
          movie_max_size_mb: 15_360
        })

      # uhd_file/0 is 20 GiB, above this profile's 15 GiB movie maximum.
      assert {:ok, score} =
               Comparator.score_file(uhd_file(), profile(%{quality_standards: standards}), :movie)

      assert score == 0.0
    end
  end
end
