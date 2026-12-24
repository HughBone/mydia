defmodule Mydia.ImportCandidates.EpisodeOrderTest do
  use Mydia.DataCase, async: true

  import Mydia.MediaFixtures
  import Mydia.SettingsFixtures

  alias Mydia.ImportCandidates
  alias Mydia.ImportCandidates.EpisodeOrder
  alias Mydia.Library.ImportCandidate

  defp candidate(path, info) do
    %ImportCandidate{
      id: path,
      relative_path: path,
      media_type: "tv_show",
      parsed_info: info
    }
  end

  defp inferred(candidates) do
    candidates
    |> EpisodeOrder.infer()
    |> Map.new(fn {c, info} -> {c.relative_path, {info["season"], info["episodes"]}} end)
  end

  describe "infer/1" do
    test "numbers unnumbered files after the previous file in filename order" do
      result =
        inferred([
          candidate("S02/Show 11 The Storm.mkv", %{"season" => 2, "episodes" => [11]}),
          candidate("S02/Show 12 The Calm.mkv", %{"season" => 2, "episodes" => [12]}),
          candidate("S02/Show 13 Dual Audio.mkv", %{"season" => 2, "episodes" => []}),
          candidate("S02/Show 14 Dual Audio.mkv", %{"season" => 2, "episodes" => []})
        ])

      assert result == %{
               "S02/Show 13 Dual Audio.mkv" => {2, [13]},
               "S02/Show 14 Dual Audio.mkv" => {2, [14]}
             }
    end

    test "sorts digit runs numerically and starts a season at 1" do
      result =
        inferred([
          candidate("S01/Ep 10.mkv", %{"season" => 1, "episodes" => []}),
          candidate("S01/Ep 2.mkv", %{"season" => 1, "episodes" => []}),
          candidate("S01/Ep 1.mkv", %{"season" => 1, "episodes" => []})
        ])

      assert result == %{
               "S01/Ep 1.mkv" => {1, [1]},
               "S01/Ep 2.mkv" => {1, [2]},
               "S01/Ep 10.mkv" => {1, [3]}
             }
    end

    test "skips numbers another file already holds" do
      result =
        inferred([
          candidate("S01/a.mkv", %{"season" => 1, "episodes" => []}),
          candidate("S01/b.mkv", %{"season" => 1, "episodes" => [1]})
        ])

      assert result == %{"S01/a.mkv" => {1, [2]}}
    end

    test "leaves manual edits, extras and files with no known season alone" do
      assert inferred([
               candidate("a.mkv", %{"season" => 1, "episodes" => [], "episode_source" => "manual"}),
               candidate("b.mkv", %{"season" => 1, "episodes" => [], "is_extra" => true})
             ]) == %{}

      assert inferred([candidate("c.mkv", %{"season" => nil, "episodes" => []})]) == %{}
    end

    test "gives a seasonless file the anchor's only season" do
      result =
        inferred([
          candidate("a.mkv", %{"season" => 3, "episodes" => [1]}),
          candidate("b.mkv", %{"episodes" => []})
        ])

      assert result == %{"b.mkv" => {3, [2]}}
    end
  end

  describe "fill_anchor/2" do
    test "persists inferred numbers marked as guessed, and a manual edit sticks" do
      lp = library_path_fixture(%{type: "series"})

      [first, second] =
        for name <- ["Show.S01E01.mkv", "Show.S01.Extra.mkv"] do
          import_candidate_fixture(%{
            library_path_id: lp.id,
            anchor_key: "show",
            relative_path: "Show/#{name}",
            media_type: "tv_show",
            parsed_info: %{"season" => 1, "episodes" => if(name =~ "E01", do: [1], else: [])}
          })
        end

      assert EpisodeOrder.fill_anchor(lp.id, "show") == 1
      assert Repo.reload!(first).parsed_info["episodes"] == [1]

      guessed = Repo.reload!(second).parsed_info
      assert guessed["episodes"] == [2]
      assert guessed["episode_source"] == "order"

      {:ok, _} = ImportCandidates.update_member_episode(second.id, "1", "")
      assert EpisodeOrder.fill_anchor(lp.id, "show") == 0
      assert Repo.reload!(second).parsed_info["episodes"] == []
    end
  end
end
