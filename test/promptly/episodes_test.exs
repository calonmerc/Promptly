defmodule Promptly.EpisodesTest do
  use Promptly.DataCase

  alias Promptly.{Episodes, Paths, Shows}
  alias Promptly.Episodes.{AiResponse, Character, Line}
  alias Promptly.Rendering.{Recording, Version}

  setup do
    on_exit(fn ->
      for d <- ~w(recordings versions), do: File.rm_rf(Path.join(Paths.data_dir(), d))
    end)
  end

  @result %{
    title: "Choosing first binoculars",
    summary: "Mara and Theo pick binoculars.",
    show_notes: "Notes",
    warnings: ["Script text not covered: \"Mara and Theo host...\""],
    characters: [
      %{
        name: "Mara",
        description: "Host",
        personality: "curious",
        voice_description: "warm alto"
      },
      %{name: "Theo", description: "Co-host", personality: "dry", voice_description: "baritone"}
    ],
    lines: [
      %{
        kind: "speech",
        character: "Mara",
        source_text: "Okay, confession.",
        spoken_text: "Okay, confession.",
        delivery: nil,
        gap_ms: 0
      },
      %{
        kind: "speech",
        character: "Theo",
        source_text: "Of course you did.",
        spoken_text: "Of course you did.",
        delivery: "laughing",
        gap_ms: 300
      },
      %{
        kind: "cue",
        character: nil,
        source_text: "[music]",
        spoken_text: "",
        delivery: nil,
        gap_ms: 200
      },
      %{
        kind: "speech",
        character: "mara",
        source_text: "Uh... what?",
        spoken_text: "Uh... what?",
        delivery: nil,
        gap_ms: -300
      }
    ]
  }

  defp analyzed(show_id \\ nil) do
    {:ok, ep} = Episodes.create_episode(%{script: "the script", show_id: show_id})

    {:ok, ep} =
      Episodes.save_analysis(ep, @result, [
        %{model: "m", request: %{"messages" => []}, raw_response: "{}", parsed: %{"title" => "x"}}
      ])

    ep
  end

  defp record!(line, name) do
    File.write!(Paths.join("recordings", name), "wav")

    Repo.insert!(%Recording{
      line_id: line.id,
      file: name,
      voice_id: "v",
      text: line.spoken_text,
      duration_ms: 100
    })
  end

  defp positions(ep),
    do: Episodes.get_episode!(ep.id).lines |> Enum.map(&{&1.position, &1.source_text})

  describe "create_episode" do
    test "a one-off has no number" do
      assert {:ok, ep} = Episodes.create_episode(%{script: "hello"})

      assert %{number: nil, one_off: true, status: "draft", show_id: nil, source_script: "hello"} =
               ep
    end

    test "numbers episodes per show" do
      {:ok, a} = Shows.create_show(%{name: "A"})
      {:ok, b} = Shows.create_show(%{name: "B"})

      numbers = fn show ->
        {:ok, e} = Episodes.create_episode(%{script: "x", show_id: show.id})
        e.number
      end

      assert [1, 2, 3] == [numbers.(a), numbers.(a), numbers.(a)]
      assert numbers.(b) == 1
      assert numbers.(a) == 4
    end

    test "numbering is max + 1 even after a delete, and accepts string show ids" do
      {:ok, show} = Shows.create_show(%{name: "A"})
      {:ok, _} = Episodes.create_episode(%{script: "x", show_id: show.id})

      {:ok, two} =
        Episodes.create_episode(%{"script" => "x", "show_id" => Integer.to_string(show.id)})

      assert two.number == 2
      {:ok, _} = Episodes.delete_episode(two)
      {:ok, again} = Episodes.create_episode(%{script: "x", show_id: show.id})
      assert again.number == 2
    end

    test "needs a script and an existing show" do
      assert {:error, cs} = Episodes.create_episode(%{script: "  "})
      assert %{source_script: _} = errors_on(cs)
      assert {:error, cs} = Episodes.create_episode(%{script: "x", show_id: 9999})
      assert %{show_id: _} = errors_on(cs)
    end
  end

  describe "list/get" do
    test "list newest first with show; get preloads everything in order" do
      {:ok, show} = Shows.create_show(%{name: "S"})
      one = analyzed()
      two = analyzed(show.id)

      assert [%{id: id2, show: %{name: "S"}}, %{id: id1, show: nil}] = Episodes.list_episodes()
      assert {id2, id1} == {two.id, one.id}
      assert [%{id: ^id2}] = Episodes.list_episodes(show_id: show.id)
      assert [%{id: ^id1}] = Episodes.list_episodes(show_id: nil)

      ep = Episodes.get_episode!(one.id)
      assert Enum.map(ep.characters, & &1.name) == ["Mara", "Theo"]
      assert Enum.map(ep.lines, & &1.position) == [1, 2, 3, 4]

      assert [
               %{character: %{name: "Mara"}},
               %{character: %{name: "Theo"}},
               %{character: nil, clip: nil},
               _
             ] = ep.lines

      assert Episodes.get_episode(-1) == nil
    end
  end

  describe "save_analysis" do
    test "stores fields, characters, lines and responses" do
      ep = analyzed()

      assert ep.status == "analyzed"
      assert ep.title == "Choosing first binoculars"
      assert ep.summary =~ "binoculars"
      assert ep.show_notes == "Notes"
      assert ep.warnings == @result.warnings

      assert [
               %{kind: "speech", position: 1, gap_ms: 0},
               %{delivery: "laughing", gap_ms: 300},
               cue,
               last
             ] = ep.lines

      assert %{kind: "cue", cue_name: "music", character_id: nil, source_text: "[music]"} = cue
      assert last.gap_ms == -300
      assert last.character.name == "Mara", "character lookup is case-insensitive"
      assert [%{personality: "curious", voice_description: "warm alto"}, _] = ep.characters

      assert [%AiResponse{model: "m", raw_response: "{}", parsed: %{"title" => "x"}}] =
               Repo.all(from r in AiResponse, where: r.episode_id == ^ep.id)
    end

    test "re-analysis replaces characters and lines and deletes old recordings" do
      ep = analyzed()
      line = hd(ep.lines)
      record!(line, "old.wav")

      {:ok, ep2} =
        Episodes.save_analysis(ep, %{@result | title: "Second", lines: [hd(@result.lines)]}, [
          %{model: "m2", raw_response: "r"}
        ])

      assert ep2.title == "Second"
      assert length(ep2.lines) == 1
      assert Repo.aggregate(Character, :count) == 2
      assert Repo.aggregate(Line, :count) == 1
      assert Repo.aggregate(Recording, :count) == 0
      refute File.exists?(Paths.join("recordings", "old.wav"))
      assert Repo.aggregate(AiResponse, :count) == 2
    end

    test "creates a character named by a line but missing from the list" do
      {:ok, ep} = Episodes.create_episode(%{script: "x"})

      result = %{
        @result
        | characters: [],
          lines: [
            %{
              kind: "speech",
              character: "Narrator",
              source_text: "A",
              spoken_text: "A",
              delivery: nil,
              gap_ms: 0
            }
          ]
      }

      {:ok, ep} = Episodes.save_analysis(ep, result)
      assert [%{name: "Narrator"}] = ep.characters
      assert hd(ep.lines).character.name == "Narrator"
    end

    test "rejects an unknown line kind and rolls everything back" do
      ep = analyzed()

      bad = %{
        @result
        | title: "Bad",
          lines: [%{kind: "weird", character: nil, source_text: "x", spoken_text: "x", gap_ms: 0}]
      }

      assert {:error, cs} = Episodes.save_analysis(ep, bad)
      assert %{kind: _} = errors_on(cs)
      again = Episodes.get_episode!(ep.id)
      assert again.title == "Choosing first binoculars"
      assert length(again.lines) == 4
    end

    test "cue_name may be given, and string keys work" do
      {:ok, ep} = Episodes.create_episode(%{script: "x"})

      result = %{
        "title" => "T",
        "characters" => [],
        "lines" => [
          %{
            "kind" => "cue",
            "cue_name" => "Theme Sting",
            "source_text" => "[SOUND: sting]",
            "spoken_text" => "",
            "gap_ms" => 0
          }
        ]
      }

      {:ok, ep} = Episodes.save_analysis(ep, result)
      assert hd(ep.lines).cue_name == "theme sting"
    end
  end

  describe "update_episode/delete_episode" do
    test "update validates the status and renumbers on a show change" do
      {:ok, show} = Shows.create_show(%{name: "S"})
      {:ok, _} = Episodes.create_episode(%{script: "x", show_id: show.id})
      ep = analyzed()

      assert {:error, cs} = Episodes.update_episode(ep, %{status: "bogus"})
      assert %{status: _} = errors_on(cs)

      assert {:ok, ep} = Episodes.update_episode(ep, %{title: "New", status: "cast"})
      assert %{title: "New", status: "cast"} = ep

      assert {:ok, ep} = Episodes.update_episode(ep, %{show_id: show.id})
      assert %{number: 2, one_off: false, show: %{id: _}} = ep
      assert {:ok, ep} = Episodes.update_episode(ep, %{show_id: nil})
      assert %{number: nil, one_off: true, show_id: nil} = ep
    end

    test "delete removes rows and files on disk" do
      ep = analyzed()
      record!(hd(ep.lines), "rec.wav")
      File.write!(Paths.join("versions", "v1.mp3"), "mp3")
      File.write!(Paths.join("versions", "v1.jpg"), "jpg")

      Repo.insert!(%Version{
        episode_id: ep.id,
        number: 1,
        mp3_file: "v1.mp3",
        cover_file: "v1.jpg"
      })

      other = analyzed()
      record!(hd(other.lines), "keep.wav")

      assert {:ok, _} = Episodes.delete_episode(ep)

      assert Episodes.get_episode(ep.id) == nil
      assert Repo.aggregate(Version, :count) == 0
      refute File.exists?(Paths.join("recordings", "rec.wav"))
      refute File.exists?(Paths.join("versions", "v1.mp3"))
      refute File.exists?(Paths.join("versions", "v1.jpg"))
      assert File.exists?(Paths.join("recordings", "keep.wav"))
      assert Repo.aggregate(Recording, :count) == 1
      assert Repo.aggregate(Line, :count) == 4
    end

    test "delete never removes files outside DATA_DIR" do
      ep = analyzed()

      outside =
        Path.join(System.tmp_dir!(), "promptly_outside_#{System.unique_integer([:positive])}")

      File.write!(outside, "x")
      on_exit(fn -> File.rm(outside) end)
      Repo.insert!(%Recording{line_id: hd(ep.lines).id, file: outside})
      assert {:ok, _} = Episodes.delete_episode(ep)
      assert File.exists?(outside)
    end
  end

  describe "characters" do
    test "set voice" do
      ep = analyzed()
      [mara | _] = ep.characters
      assert {:ok, %{voice_id: "v1"}} = Episodes.set_character_voice(mara, "v1")
      assert {:ok, %{voice_id: nil}} = Episodes.set_character_voice(mara, "")

      assert {:ok, %{description: "Changed"}} =
               Episodes.update_character(mara, %{description: "Changed", episode_id: 999})

      assert Episodes.get_character!(mara.id).episode_id == ep.id
    end
  end

  describe "lines" do
    test "editing text, character or delivery invalidates the recording; gap does not" do
      ep = analyzed()
      [l1, l2 | _] = ep.lines
      [mara, theo] = ep.characters

      record!(l1, "a.wav")
      assert {:ok, _} = Episodes.update_line(l1, %{gap_ms: 500})
      assert Repo.aggregate(Recording, :count) == 1
      assert File.exists?(Paths.join("recordings", "a.wav"))

      assert {:ok, %{spoken_text: "Okay, confession!"}} =
               Episodes.update_line(l1, %{spoken_text: "Okay, confession!"})

      assert Repo.aggregate(Recording, :count) == 0
      refute File.exists?(Paths.join("recordings", "a.wav"))

      for attrs <- [%{delivery: "whispering"}, %{character_id: mara.id}] do
        record!(l2, "b.wav")
        l2 = Repo.get!(Line, l2.id)
        assert {:ok, _} = Episodes.update_line(l2, attrs)
        assert Repo.aggregate(Recording, :count) == 0
        refute File.exists?(Paths.join("recordings", "b.wav"))
      end

      # setting the same value changes nothing
      l3 = Repo.get!(Line, l2.id)
      record!(l3, "c.wav")

      assert {:ok, _} =
               Episodes.update_line(l3, %{delivery: l3.delivery, character_id: l3.character_id})

      assert Repo.aggregate(Recording, :count) == 1
      _ = theo
    end

    test "a character from another episode is rejected" do
      ep = analyzed()
      other = analyzed()

      assert {:error, cs} =
               Episodes.update_line(hd(ep.lines), %{character_id: hd(other.characters).id})

      assert %{character_id: _} = errors_on(cs)
      assert {:error, cs} = Episodes.update_line(hd(ep.lines), %{kind: "bogus"})
      assert %{kind: _} = errors_on(cs)
    end

    test "add_line inserts after a position and keeps positions dense" do
      ep = analyzed()
      mara = hd(ep.characters)

      assert {:ok, line} =
               Episodes.add_line(ep, 2, %{
                 character_id: mara.id,
                 source_text: "New",
                 spoken_text: "New"
               })

      assert %{position: 3, kind: "speech", gap_ms: 300} = line
      assert line.character.name == "Mara"

      assert [
               {1, "Okay, confession."},
               {2, "Of course you did."},
               {3, "New"},
               {4, "[music]"},
               {5, "Uh... what?"}
             ] == positions(ep)

      assert {:ok, %{position: 1}} =
               Episodes.add_line(ep, 0, %{source_text: "Top", spoken_text: "Top"})

      assert {:ok, %{position: 7}} =
               Episodes.add_line(ep, 6, %{source_text: "End", spoken_text: "End"})

      assert Enum.map(positions(ep), &elem(&1, 0)) == Enum.to_list(1..7)

      assert {:ok, %{kind: "cue"}} =
               Episodes.add_line(ep, 1, %{kind: "cue", cue_name: "x", source_text: "[x]"})
    end

    test "delete_line removes its recording, closes the gap" do
      ep = analyzed()
      [_, l2 | _] = ep.lines
      record!(l2, "gone.wav")

      assert {:ok, _} = Episodes.delete_line(l2)
      assert Repo.aggregate(Recording, :count) == 0
      refute File.exists?(Paths.join("recordings", "gone.wav"))
      assert [{1, "Okay, confession."}, {2, "[music]"}, {3, "Uh... what?"}] == positions(ep)
    end

    test "move_line swaps with its neighbour; edges are no-ops" do
      ep = analyzed()
      [l1, l2, l3, l4] = ep.lines

      assert {:ok, %{position: 1}} = Episodes.move_line(l2, :up)

      assert [
               {1, "Of course you did."},
               {2, "Okay, confession."},
               {3, "[music]"},
               {4, "Uh... what?"}
             ] == positions(ep)

      assert {:ok, %{position: 4}} = Episodes.move_line(l3, :down)

      assert [
               {1, "Of course you did."},
               {2, "Okay, confession."},
               {3, "Uh... what?"},
               {4, "[music]"}
             ] == positions(ep)

      assert {:ok, %{position: 4}} = Episodes.move_line(l3, :down)
      assert {:ok, %{position: 1}} = Episodes.move_line(l2, :up)
      assert Enum.map(positions(ep), &elem(&1, 0)) == [1, 2, 3, 4]
      _ = {l1, l4}
    end

    test "moving does not invalidate recordings" do
      ep = analyzed()
      record!(Enum.at(ep.lines, 1), "m.wav")
      {:ok, _} = Episodes.move_line(Enum.at(ep.lines, 1), :up)
      assert Repo.aggregate(Recording, :count) == 1
    end
  end

  describe "set_cue_clip" do
    test "assigns a clip or drops, and remembers the choice" do
      {:ok, clip} =
        Promptly.Library.create_clip(%{name: "Sting", kind: "sfx", file: "s.wav", cues: []})

      {:ok, show} = Shows.create_show(%{name: "S"})
      ep = analyzed(show.id)
      cue = Enum.at(ep.lines, 2)

      assert {:ok, %{clip_id: id, clip: %{name: "Sting"}}} = Episodes.set_cue_clip(cue, clip.id)
      assert id == clip.id
      assert Promptly.Library.remembered_cue("music", show.id) == {:clip, clip}
      assert Promptly.Library.remembered_cue("music", nil) == {:clip, clip}

      assert {:ok, %{clip_id: nil}} = Episodes.set_cue_clip(cue, :drop)
      assert Promptly.Library.remembered_cue("music", show.id) == :drop
      assert Promptly.Library.unmatched_cues(Episodes.get_episode!(ep.id)) == []

      assert {:ok, %{clip_id: nil}} = Episodes.set_cue_clip(cue, nil)
    end

    test "only cue lines" do
      ep = analyzed()
      assert {:error, cs} = Episodes.set_cue_clip(hd(ep.lines), :drop)
      assert %{kind: _} = errors_on(cs)
    end

    test "an unknown clip id is an error" do
      ep = analyzed()
      assert {:error, _} = Episodes.set_cue_clip(Enum.at(ep.lines, 2), 99_999)
    end
  end
end
