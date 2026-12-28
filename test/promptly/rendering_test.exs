defmodule Promptly.RenderingTest do
  use Promptly.RenderingCase

  alias Promptly.Rendering
  alias Promptly.Rendering.{Recording, Version, Worker}
  alias Promptly.Shows.Pronunciation, as: Pron
  alias Promptly.Voices.VoiceSetting

  @wav_ms 700

  setup do
    {:ok, wav: wav_binary(@wav_ms)}
  end

  defp stub_tts(wav) do
    stub(Promptly.TTS.ClientMock, :speak, fn _settings, req ->
      send(self(), {:spoke, req})
      {:ok, wav}
    end)
  end

  defp stub_clips(dir) do
    stub(Promptly.Audio.SourceMock, :path, fn clip ->
      {:ok, wav_file(dir, "clip-#{clip.id}.wav", 500, 880)}
    end)
  end

  # Mara (voice "v-mara") and Theo (voice "v-theo"), three speech lines.
  defp scenario(attrs \\ %{}) do
    episode = insert_episode(attrs)
    mara = insert_character(episode, "Mara", "v-mara")
    theo = insert_character(episode, "Theo", "v-theo")
    l1 = speech(episode, 1, mara, "Okay, confession. I bought the telescope first.")
    l2 = speech(episode, 2, theo, "Of course you did.", %{delivery: "laughing", gap_ms: -300})
    l3 = speech(episode, 3, mara, "It's been in the closet for eight months.")
    %{episode: episode, mara: mara, theo: theo, lines: [l1, l2, l3]}
  end

  defp perform(episode_id, extra \\ %{}),
    do: perform_job(Worker, Map.merge(%{"episode_id" => episode_id}, extra))

  describe "enqueueing" do
    test "start_render is unique per episode" do
      %{episode: ep} = scenario()
      assert {:ok, %{conflict?: false}} = Rendering.start_render(ep.id)
      assert {:ok, %{conflict?: true}} = Rendering.start_render(ep.id)
      assert [_] = all_enqueued(worker: Worker)
      assert_enqueued(worker: Worker, queue: :render, args: %{episode_id: ep.id})
    end

    test "start_redo enqueues with the line id" do
      %{episode: ep, lines: [l1 | _]} = scenario()
      assert {:ok, _} = Rendering.start_redo(l1.id)
      assert_enqueued(worker: Worker, args: %{episode_id: ep.id, line_id: l1.id})
      assert {:error, :not_found} = Rendering.start_redo(0)
    end
  end

  describe "full render" do
    test "records, stitches, tags, covers and creates version 1", %{wav: wav, data_dir: dir} do
      show = insert_show(%{name: "Backyard Astronomy", author: "Mara & Theo"})
      intro = insert_clip(%{kind: "intro"})
      outro = insert_clip(%{kind: "outro"})

      {:ok, show} =
        show
        |> Ecto.Changeset.change(%{intro_clip_id: intro.id, outro_clip_id: outro.id})
        |> Repo.update()

      %{episode: ep, mara: mara, lines: [l1, l2, l3]} = scenario(%{show_id: show.id})
      cue_clip = insert_clip(%{kind: "sfx"})

      insert_line(ep, 4, %{
        kind: "cue",
        cue_name: "music",
        clip_id: cue_clip.id,
        character_id: nil
      })

      insert_line(ep, 5, %{kind: "cue", cue_name: "dropped", clip_id: nil})
      speech(ep, 6, mara, "Uh... what does ten by fifty even mean?")

      Repo.insert!(%Pron{show_id: nil, term: "telescope", spoken: "tele-scope"})
      Repo.insert!(%Pron{show_id: show.id, term: "TELESCOPE", spoken: "TELL-uh-scope"})
      Repo.insert!(%Pron{show_id: show.id, term: "Mara", spoken: "MAH-rah"})

      stub_tts(wav)
      stub_clips(Path.join(dir, "clips"))
      Rendering.subscribe(ep.id)

      assert :ok = perform(ep.id)

      # pronunciation reaches the TTS only, show entry beats the shared one
      assert_received {:spoke,
                       %{input: "Okay, confession. I bought the TELL-uh-scope first."} = req}

      assert req.voice == "v-mara"
      assert req.instructions == nil
      assert is_integer(req.seed)
      assert_received {:spoke, %{voice: "v-theo", instructions: "laughing"}}

      rec = Repo.get_by!(Recording, line_id: l1.id)
      assert rec.text == "Okay, confession. I bought the telescope first."
      assert rec.voice_id == "v-mara"
      assert rec.duration_ms in (@wav_ms - 30)..(@wav_ms + 30)
      assert File.exists?(Rendering.recording_path(rec))
      assert Repo.aggregate(Recording, :count) == 4

      # progress messages
      assert_received {:render_progress, %{stage: :recording, done: 0, total: 4, line_id: id}}
                      when id == l1.id

      assert_received {:render_progress, %{stage: :stitching}}
      assert_received {:render_progress, %{stage: :done, done: 4, total: 4}}
      assert %{stage: :done} = Rendering.progress(ep.id)

      # version
      assert [%Version{number: 1} = v] = Rendering.list_versions(ep.id)
      assert Rendering.get_version!(v.id).id == v.id
      assert Repo.get!(Promptly.Episodes.Episode, ep.id).status == "rendered"
      mp3 = Rendering.version_path(v, :mp3)
      assert File.exists?(mp3) and File.exists?(Rendering.version_path(v, :cover))
      assert v.size_bytes == File.stat!(mp3).size

      info = probe!(mp3)
      audio = Enum.find(info["streams"], &(&1["codec_type"] == "audio"))
      video = Enum.find(info["streams"], &(&1["codec_type"] == "video"))
      assert audio["codec_name"] == "mp3"
      assert audio["sample_rate"] == "44100"
      assert audio["channels"] == 2
      assert_in_delta String.to_integer(audio["bit_rate"]), 128_000, 4_000
      assert video["codec_name"] == "mjpeg"
      assert video["disposition"]["attached_pic"] == 1
      assert {video["width"], video["height"]} == {3000, 3000}

      tags = info["format"]["tags"] |> Map.new(fn {k, v} -> {String.downcase(k), v} end)
      assert tags["title"] == "Choosing First Binoculars"
      assert tags["album"] == "Backyard Astronomy"
      assert tags["artist"] == "Mara & Theo"
      assert tags["track"] == "3"
      assert tags["comment"] =~ "Notes line one."
      assert tags["comment"] =~ "Line two; with = signs"

      # duration: intro(.5) + 4 speech (.7 each) + cue(.5) + outro(.5) + gaps, minus one overlap
      assert_in_delta v.duration_ms, 6_000, 1_500
      assert_in_delta v.duration_ms, String.to_float(info["format"]["duration"]) * 1000, 50

      # loudness
      %{lufs: lufs, true_peak: tp} = loudness!(mp3)
      assert_in_delta lufs, -16.0, 1.0
      assert tp <= -1.0

      # snapshot
      snap = v.snapshot
      assert snap["script"] == "Mara: Hi"
      assert length(snap["lines"]) == 6
      line1 = Enum.find(snap["lines"], &(&1["id"] == l1.id))
      assert line1["recording"]["text"] == "Okay, confession. I bought the telescope first."
      assert line1["recording"]["voice_id"] == "v-mara"
      assert is_integer(line1["recording"]["seed"])
      assert Enum.any?(snap["characters"], &(&1["voice_id"] == "v-theo"))

      assert %{"term" => "TELESCOPE", "spoken" => "TELL-uh-scope", "scope" => "show"} in snap[
               "pronunciations"
             ]

      assert Enum.find(snap["lines"], &(&1["id"] == l2.id))["start_ms"] > 0
      assert l3.id in Enum.map(snap["lines"], & &1["id"])
      assert snap == v.snapshot |> Jason.encode!() |> Jason.decode!()
    end

    test "one-offs use settings for album and artist", %{wav: wav} do
      {:ok, _} = Promptly.Settings.update(%{oneoffs_title: "My One-offs", oneoffs_author: "Kyle"})
      %{episode: ep} = scenario(%{one_off: true, number: nil})
      stub_tts(wav)
      assert :ok = perform(ep.id)
      [v] = Rendering.list_versions(ep.id)
      tags = probe!(Rendering.version_path(v, :mp3))["format"]["tags"]
      assert tags["album"] == "My One-offs"
      assert tags["artist"] == "Kyle"
      refute Map.has_key?(tags, "track")
    end

    test "an episode's own author and title win in the MP3 tags", %{wav: wav} do
      {:ok, _} = Promptly.Settings.update(%{oneoffs_title: "My One-offs", oneoffs_author: "Kyle"})

      %{episode: ep} =
        scenario(%{one_off: true, number: nil, author: "Guest Host", title: "Custom"})

      stub_tts(wav)
      assert :ok = perform(ep.id)
      [v] = Rendering.list_versions(ep.id)
      tags = probe!(Rendering.version_path(v, :mp3))["format"]["tags"]
      assert tags["artist"] == "Guest Host"
      assert tags["title"] == "Custom"
      # the album is still the feed name
      assert tags["album"] == "My One-offs"
    end

    test "instructions are not sent when disabled for the voice", %{wav: wav} do
      %{episode: ep} = scenario()
      Repo.insert!(%VoiceSetting{voice_id: "v-theo", instructions_enabled: false})
      stub_tts(wav)
      assert :ok = perform(ep.id)
      assert_received {:spoke, %{voice: "v-theo", instructions: nil}}
    end

    test "text over 4096 chars is split and the WAVs joined", %{wav: _wav} do
      ep = insert_episode()
      mara = insert_character(ep, "Mara", "v-mara")
      long = String.duplicate("This is a sentence of moderate length. ", 220)
      line = speech(ep, 1, mara, long)

      expect(Promptly.TTS.ClientMock, :speak, 3, fn _s, req ->
        assert String.length(req.input) <= 4096
        send(self(), {:spoke, req})
        {:ok, wav_binary(400)}
      end)

      assert :ok = perform(ep.id)
      assert_received {:spoke, %{seed: seed}}
      assert_received {:spoke, %{seed: ^seed}}
      rec = Repo.get_by!(Recording, line_id: line.id)
      assert rec.duration_ms in 1_150..1_250
      assert rec.text == String.trim(long) or rec.text == long
    end
  end

  describe "failures and resume" do
    test "rate limit waits Retry-After then retries", %{wav: wav} do
      ep = insert_episode()
      mara = insert_character(ep, "Mara", "v-mara")
      speech(ep, 1, mara, "Hello there.")
      {:ok, calls} = Agent.start_link(fn -> 0 end)

      expect(Promptly.TTS.ClientMock, :speak, 2, fn _s, _req ->
        case Agent.get_and_update(calls, &{&1, &1 + 1}) do
          0 -> {:error, {:rate_limited, 7}}
          _ -> {:ok, wav}
        end
      end)

      assert :ok = perform(ep.id)
      assert_received {:slept, 7000}
    end

    test "out of memory stops with a plain error, keeps finished lines, then resumes", %{wav: wav} do
      %{episode: ep, lines: [l1, l2, l3]} = scenario()
      Rendering.subscribe(ep.id)
      {:ok, n} = Agent.start_link(fn -> 0 end)

      expect(Promptly.TTS.ClientMock, :speak, 2, fn _s, _req ->
        case Agent.get_and_update(n, &{&1, &1 + 1}) do
          0 -> {:ok, wav}
          _ -> {:error, {:out_of_memory, "CUDA out of memory. Tried to allocate 2 GiB"}}
        end
      end)

      assert {:cancel, message} = perform(ep.id)
      assert message =~ "ran out of GPU memory"
      assert message =~ "Finished lines are kept"
      assert_received {:render_progress, %{stage: :error, done: 1, total: 3, message: ^message}}
      assert %{stage: :error} = Rendering.progress(ep.id)

      assert [l1.id] == Repo.all(from r in Recording, select: r.line_id)
      assert Rendering.list_versions(ep.id) == []
      first = Repo.get_by!(Recording, line_id: l1.id)

      # resume: exactly the two missing lines are recorded
      expect(Promptly.TTS.ClientMock, :speak, 2, fn _s, _req -> {:ok, wav} end)
      assert :ok = perform(ep.id)
      assert Repo.get_by!(Recording, line_id: l1.id).id == first.id
      assert Repo.get_by!(Recording, line_id: l1.id).file == first.file

      assert Enum.sort(Repo.all(from r in Recording, select: r.line_id)) ==
               Enum.sort([l1.id, l2.id, l3.id])

      assert [%{number: 1}] = Rendering.list_versions(ep.id)
    end

    test "another TTS error and a missing voice give readable messages", %{wav: wav} do
      ep = insert_episode()
      nobody = insert_character(ep, "Nobody", nil)
      speech(ep, 1, nobody, "Hi.")
      assert {:cancel, msg} = perform(ep.id)
      assert msg =~ "Nobody has no voice"

      Repo.delete_all(Promptly.Episodes.Line)
      mara = insert_character(ep, "Mara", "v-mara")
      speech(ep, 1, mara, "Hi.")

      expect(Promptly.TTS.ClientMock, :speak, fn _, _ ->
        {:error, {:http, 400, "unknown voice"}}
      end)

      assert {:cancel, msg} = perform(ep.id)
      assert msg =~ "400" and msg =~ "unknown voice"
      _ = wav
    end
  end

  describe "redo" do
    test "records only that line, with a fresh seed, and makes a new version", %{wav: wav} do
      %{episode: ep, lines: [_l1, l2, _l3]} = scenario()
      stub_tts(wav)
      assert :ok = perform(ep.id)
      old = Repo.get_by!(Recording, line_id: l2.id)
      old_path = Rendering.recording_path(old)
      assert File.exists?(old_path)
      for _ <- 1..3, do: assert_received({:spoke, _})

      expect(Promptly.TTS.ClientMock, :speak, 1, fn _s, req ->
        assert req.voice == "v-theo"
        send(self(), {:redo_req, req})
        {:ok, wav}
      end)

      assert :ok = perform(ep.id, %{"line_id" => l2.id})
      assert_received {:redo_req, %{seed: new_seed}}
      assert new_seed != old.seed

      new = Repo.get_by!(Recording, line_id: l2.id)
      assert new.file != old.file and new.seed == new_seed
      refute File.exists?(old_path)
      assert File.exists?(Rendering.recording_path(new))
      assert Repo.aggregate(Recording, :count) == 3
      assert [%{number: 2}, %{number: 1}] = Rendering.list_versions(ep.id)
    end

    test "redo of a cue line is rejected" do
      %{episode: ep} = scenario()
      cue = insert_line(ep, 9, %{kind: "cue", cue_name: "x"})
      assert {:cancel, msg} = perform(ep.id, %{"line_id" => cue.id})
      assert msg =~ "not a speech line"
    end

    test "an edited line is no longer 'current' and is recorded again on render", %{wav: wav} do
      %{episode: ep, lines: [l1 | _]} = scenario()
      stub_tts(wav)
      assert :ok = perform(ep.id)
      l1 |> Ecto.Changeset.change(%{spoken_text: "A different sentence."}) |> Repo.update!()

      expect(Promptly.TTS.ClientMock, :speak, 1, fn _s, req ->
        assert req.input == "A different sentence."
        {:ok, wav}
      end)

      assert :ok = perform(ep.id)
    end
  end

  describe "stitching at scale" do
    @tag timeout: 300_000
    test "300+ lines in one run, no argument-length problem" do
      ep = insert_episode()
      mara = insert_character(ep, "Mara", "v-mara")
      theo = insert_character(ep, "Theo", "v-theo")
      tiny = wav_binary(120)
      stub_tts(tiny)

      for i <- 1..320 do
        speech(ep, i, if(rem(i, 2) == 0, do: mara, else: theo), "Line number #{i}.", %{
          gap_ms: if(rem(i, 7) == 0, do: -200, else: 80)
        })
      end

      assert :ok = perform(ep.id)
      [v] = Rendering.list_versions(ep.id)
      info = probe!(Rendering.version_path(v, :mp3))
      secs = String.to_float(info["format"]["duration"])
      # 320 * 0.12 s + about 300 gaps of 80 ms, minus overlaps
      assert secs > 50 and secs < 80
      assert_in_delta loudness!(Rendering.version_path(v, :mp3)).lufs, -16.0, 1.5
      assert length(v.snapshot["lines"]) == 320
    end
  end

  describe "versions" do
    test "delete removes row and files; published versions are protected", %{wav: wav} do
      %{episode: ep} = scenario()
      stub_tts(wav)
      assert :ok = perform(ep.id)
      [v] = Rendering.list_versions(ep.id)
      mp3 = Rendering.version_path(v, :mp3)
      cover = Rendering.version_path(v, :cover)

      Repo.query!(
        "INSERT INTO publications (guid, episode_id, version_id, inserted_at, updated_at) VALUES ('g', ?, ?, datetime('now'), datetime('now'))",
        [ep.id, v.id]
      )

      assert {:error, :published} = Rendering.delete_version(v)
      assert File.exists?(mp3)
      Repo.query!("DELETE FROM publications")

      assert {:ok, _} = Rendering.delete_version(v.id)
      refute File.exists?(mp3) or File.exists?(cover)
      assert Rendering.list_versions(ep.id) == []
    end

    test "progress/1 without a run is derived from the database" do
      %{episode: ep} = scenario()
      assert %{stage: :idle, done: 0, total: 3} = Rendering.progress(ep.id)
    end
  end
end
