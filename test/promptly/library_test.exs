defmodule Promptly.LibraryTest do
  use Promptly.DataCase

  alias Promptly.{Episodes, Library, Paths, Shows}

  setup do
    dir = Path.join(System.tmp_dir!(), "promptly_lib_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    on_exit(fn ->
      File.rm_rf(dir)
      File.rm_rf(Path.join(Paths.data_dir(), "clips"))
    end)

    {:ok, dir: dir}
  end

  # A real 1.5 s sine tone made with ffmpeg at test time.
  defp tone(dir, name \\ "tone.wav") do
    path = Path.join(dir, name)

    {_, 0} =
      System.cmd(
        "ffmpeg",
        ~w(-v error -y -f lavfi -i sine=frequency=440:duration=1.5) ++ [path],
        stderr_to_stdout: true
      )

    path
  end

  defp upload!(dir, name, kind \\ "sfx") do
    {:ok, clip} =
      Library.add_clip_from_upload(%{
        path: tone(dir, "#{System.unique_integer([:positive])}.wav"),
        name: name,
        kind: kind
      })

    clip
  end

  describe "add_clip_from_upload/1" do
    test "copies the file, probes the duration and stores cue names", %{dir: dir} do
      src = tone(dir)

      assert {:ok, clip} =
               Library.add_clip_from_upload(%{path: src, name: "Music", kind: "music"})

      assert clip.name == "Music"
      assert clip.kind == "music"
      assert clip.cues == ["music"]
      assert_in_delta clip.duration_ms, 1500, 60
      assert File.regular?(Paths.join("clips", clip.file))
      assert Path.extname(clip.file) == ".wav"
      assert File.regular?(src), "the upload source is left alone"
      assert {:ok, _} = Promptly.Audio.Upload.path(clip)
    end

    test "rejects a file that is not audio and leaves nothing behind", %{dir: dir} do
      bad = Path.join(dir, "notes.wav")
      File.write!(bad, "this is not audio")

      assert {:error, cs} = Library.add_clip_from_upload(%{path: bad, name: "Bad", kind: "sfx"})
      assert "is not an audio file" in errors_on(cs).file
      assert File.ls!(Paths.dir("clips")) == []
    end

    test "rejects a missing file, a bad kind and a duplicate name", %{dir: dir} do
      assert {:error, cs} =
               Library.add_clip_from_upload(%{path: "/nope/x.wav", name: "A", kind: "sfx"})

      assert %{file: _} = errors_on(cs)

      assert {:error, cs} =
               Library.add_clip_from_upload(%{path: tone(dir), name: "A", kind: "bogus"})

      assert %{kind: _} = errors_on(cs)

      assert {:error, cs} =
               Library.add_clip_from_upload(%{path: tone(dir), name: " ", kind: "sfx"})

      assert %{name: _} = errors_on(cs)

      upload!(dir, "Dup")
      before = File.ls!(Paths.dir("clips"))

      assert {:error, cs} =
               Library.add_clip_from_upload(%{path: tone(dir), name: "Dup", kind: "sfx"})

      assert "has already been taken" in errors_on(cs).name
      assert File.ls!(Paths.dir("clips")) == before
    end

    test "custom cues are normalized", %{dir: dir} do
      {:ok, clip} =
        Library.add_clip_from_upload(%{
          path: tone(dir),
          name: "Whoosh",
          kind: "sfx",
          cues: ["[Whoosh]", "Swish", "swish"]
        })

      assert clip.cues == ["whoosh", "swish"]
    end
  end

  describe "clips" do
    test "update (cues) and list by kind", %{dir: dir} do
      a = upload!(dir, "Alpha", "intro")
      b = upload!(dir, "beta", "sfx")
      assert Enum.map(Library.list_clips(), & &1.id) == [a.id, b.id]
      assert Enum.map(Library.list_clips(kind: "sfx"), & &1.id) == [b.id]

      assert {:ok, b} = Library.update_clip(b, %{cues: ["Ding", "[Bell]"], file: "ignored.wav"})
      assert b.cues == ["ding", "bell"]
      refute b.file == "ignored.wav"
    end

    test "delete removes the file and clears references", %{dir: dir} do
      clip = upload!(dir, "Gone", "intro")
      {:ok, show} = Shows.create_show(%{name: "S", intro_clip_id: clip.id})
      {:ok, ep} = Episodes.create_episode(%{script: "x", show_id: show.id})
      {:ok, ep} = save_cue_episode(ep, ["music"])
      [line] = ep.lines
      {:ok, _} = Episodes.set_cue_clip(line, clip.id)

      assert Library.remembered_cue("music", show.id) == {:clip, clip}
      assert {:ok, _} = Library.delete_clip(clip)

      refute File.exists?(Paths.join("clips", clip.file))
      assert Shows.get_show!(show.id).intro_clip_id == nil
      assert Episodes.get_episode!(ep.id).lines |> hd() |> Map.get(:clip_id) == nil
      assert Library.remembered_cue("music", show.id) == nil
    end
  end

  describe "cue matching" do
    test "find_clip_for_cue is case-insensitive and ignores brackets", %{dir: dir} do
      clip = upload!(dir, "Music", "music")
      assert Library.find_clip_for_cue("music").id == clip.id
      assert Library.find_clip_for_cue("[MUSIC]").id == clip.id
      assert Library.find_clip_for_cue(" Music ").id == clip.id
      assert Library.find_clip_for_cue("applause") == nil
      assert Library.find_clip_for_cue(nil) == nil
    end

    test "remembered_cue: show beats shared, drop is remembered", %{dir: dir} do
      c1 = upload!(dir, "One")
      c2 = upload!(dir, "Two")
      {:ok, show} = Shows.create_show(%{name: "S"})

      assert Library.remembered_cue("sting", show.id) == nil
      {:ok, _} = Library.remember_cue("Sting", nil, c1.id)
      assert Library.remembered_cue("sting", nil) == {:clip, c1}
      assert Library.remembered_cue("[STING]", show.id) == {:clip, c1}

      {:ok, _} = Library.remember_cue("sting", show.id, c2.id)
      assert Library.remembered_cue("sting", show.id) == {:clip, c2}
      assert Library.remembered_cue("sting", nil) == {:clip, c1}

      {:ok, _} = Library.remember_cue("sting", show.id, :drop)
      assert Library.remembered_cue("sting", show.id) == :drop
      assert Repo.aggregate(Promptly.Library.CueMemory, :count) == 2
    end

    test "unmatched_cues and auto_assign_cues", %{dir: dir} do
      music = upload!(dir, "Music", "music")
      {:ok, ep} = Episodes.create_episode(%{script: "x"})
      {:ok, ep} = save_cue_episode(ep, ["music", "applause", "door slam"])

      assert Enum.map(Library.unmatched_cues(ep), & &1.cue_name) == ["applause", "door slam"]

      assert Library.auto_assign_cues(ep) == 1
      ep = Episodes.get_episode!(ep.id)
      assert [%{clip_id: id}, %{clip_id: nil}, %{clip_id: nil}] = ep.lines
      assert id == music.id

      # assign one, drop the other: nothing is left
      [_, applause, slam] = ep.lines
      {:ok, _} = Episodes.set_cue_clip(applause, music.id)
      {:ok, _} = Episodes.set_cue_clip(slam, :drop)
      assert Library.unmatched_cues(Episodes.get_episode!(ep.id)) == []
      assert Library.cue_resolution(Episodes.get_line!(slam.id)) == :drop
    end

    test "a remembered choice resolves the same cue in a later episode", %{dir: dir} do
      clip = upload!(dir, "Whoosh")
      {:ok, show} = Shows.create_show(%{name: "S"})
      {:ok, ep1} = Episodes.create_episode(%{script: "x", show_id: show.id})
      {:ok, ep1} = save_cue_episode(ep1, ["swoosh"])
      {:ok, _} = Episodes.set_cue_clip(hd(ep1.lines), clip.id)

      {:ok, ep2} = Episodes.create_episode(%{script: "y", show_id: show.id})
      {:ok, ep2} = save_cue_episode(ep2, ["swoosh"])
      assert Library.unmatched_cues(ep2) == []
      assert {:clip, ^clip} = Library.cue_resolution(hd(ep2.lines))

      # shared memory covers a one-off too
      {:ok, ep3} = Episodes.create_episode(%{script: "z"})
      {:ok, ep3} = save_cue_episode(ep3, ["swoosh"])
      assert Library.unmatched_cues(ep3) == []
    end
  end

  def save_cue_episode(ep, cues) do
    Episodes.save_analysis(ep, %{
      title: "T",
      summary: "S",
      show_notes: "N",
      warnings: [],
      characters: [],
      lines:
        Enum.map(
          cues,
          &%{
            kind: "cue",
            character: nil,
            source_text: "[#{&1}]",
            spoken_text: "",
            delivery: nil,
            gap_ms: 0
          }
        )
    })
  end
end
