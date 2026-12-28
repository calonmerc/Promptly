defmodule Promptly.ReplaceScriptTest do
  use Promptly.DataCase

  use Oban.Testing,
    repo: Promptly.Repo,
    engine: Oban.Engines.Lite,
    notifier: Oban.Notifiers.Isolated

  import Mox

  alias Promptly.{AIStub, Episodes, Pipeline, Repo, Settings, Shows, Voices}
  alias Promptly.AI.ClientMock
  alias Promptly.Pipeline.Worker
  alias Promptly.Rendering.Version
  alias Promptly.Rendering.Worker, as: RenderWorker
  alias Promptly.TTS.ClientMock, as: TTSMock

  setup :verify_on_exit!

  @old "Mara: Hello there.\nTheo: Hi, Mara."
  @new "Mara: Welcome back.\nIvy: Glad to be here."

  setup do
    Voices.clear_cache()
    {:ok, _} = Settings.update(%{ai_base_url: "http://ai.test/v1", ai_model: "m"})

    stub(TTSMock, :voices, fn _ ->
      {:ok,
       [
         %{id: "v-mara", name: "Marlowe", description: "", language: "en", audio_url: nil},
         %{id: "v-ivy", name: "Ivy", description: "", language: "en", audio_url: nil}
       ]}
    end)

    :ok
  end

  defp speech(character, text),
    do: %{
      "kind" => "speech",
      "character" => character,
      "source_text" => text,
      "spoken_text" => text,
      "delivery" => nil,
      "gap_ms" => 300
    }

  defp analysis(title, chars, lines) do
    Jason.encode!(%{
      "title" => title,
      "summary" => "s",
      "show_notes" => "n",
      "characters" =>
        for(c <- chars, do: %{"name" => c, "description" => "AI #{c}", "personality" => "AI p"}),
      "lines" => lines
    })
  end

  defp old_reply,
    do:
      analysis("Old", ["Mara", "Theo"], [
        speech("Mara", "Hello there."),
        speech("Theo", "Hi, Mara.")
      ])

  defp new_reply,
    do:
      analysis("New", ["Mara", "Ivy"], [
        speech("Mara", "Welcome back."),
        speech("Ivy", "Glad to be here.")
      ])

  defp analyzed_episode(attrs \\ %{}) do
    stub(ClientMock, :chat, AIStub.chat(old_reply()))
    {:ok, ep} = Episodes.create_episode(Map.merge(%{script: @old}, attrs))
    {:ok, ep} = Pipeline.reanalyze(ep, @old)
    ep
  end

  defp char(ep, name), do: Enum.find(ep.characters, &(&1.name == name))

  defp add_version!(ep) do
    Repo.insert!(%Version{
      episode_id: ep.id,
      number: 1,
      mp3_file: "v.mp3",
      duration_ms: 1000,
      size_bytes: 5
    })
  end

  describe "reanalyze/2" do
    test "analysis writes voice descriptions for every speaker" do
      ep = analyzed_episode()

      assert %{voice_age: "child", voice_description: "Voice number 1."} = char(ep, "Mara")
      assert %{voice_age: "young adult", voice_pitch: "low"} = char(ep, "Theo")
      assert ep.warnings == []
      assert ep.status == "analyzed"
    end

    test "replaces script, lines and episode details; keeps versions" do
      ep = analyzed_episode()
      add_version!(ep)
      assert ep.title == "Old"

      stub(ClientMock, :chat, AIStub.chat(new_reply()))
      assert {:ok, ep} = Pipeline.reanalyze(ep, @new)

      assert ep.source_script == @new
      assert ep.title == "New"
      assert ep.status == "analyzed"
      assert Enum.map(ep.lines, & &1.source_text) == ["Welcome back.", "Glad to be here."]
      assert Enum.sort(Enum.map(ep.characters, & &1.name)) == ["Ivy", "Mara"]
      assert Enum.all?(ep.characters, & &1.voice_age)

      assert [%Version{number: 1}] = Promptly.Rendering.list_versions(ep.id)
    end

    test "same-named characters keep their voice pick" do
      ep = analyzed_episode()
      {:ok, _} = Episodes.set_character_voice(char(ep, "Mara"), "v-mara")

      stub(ClientMock, :chat, AIStub.chat(new_reply()))
      {:ok, ep} = Pipeline.reanalyze(ep, @new)

      mara = char(ep, "Mara")
      assert mara.voice_id == "v-mara"
      # not edited by hand, so the new analysis wins
      refute mara.edited
      assert mara.description == "AI Mara"
      assert char(ep, "Ivy").voice_id == nil
    end

    test "edited characters keep their edits, and their voice is sent as fixed" do
      ep = analyzed_episode()

      {:ok, _} =
        Episodes.edit_character(char(ep, "Mara"), %{
          "description" => "Written by hand",
          "personality" => "Hand p",
          "voice_description" => "A hand-written voice.",
          "voice_age" => "older",
          "voice_pitch" => "very low",
          "voice_tone" => "dry",
          "voice_pace" => "very slow"
        })

      fixed_seen = :counters.new(1, [])

      stub(ClientMock, :chat, fn s, messages, opts ->
        if AIStub.voices_request?(opts) do
          [_, %{content: user}] = messages
          if user =~ ~s("fixed":{"age":"older"), do: :counters.add(fixed_seen, 1, 1)
        end

        AIStub.chat(new_reply()).(s, messages, opts)
      end)

      {:ok, ep} = Pipeline.reanalyze(Episodes.reload(ep), @new)

      mara = char(ep, "Mara")
      assert mara.edited
      assert mara.description == "Written by hand"
      assert mara.personality == "Hand p"
      assert mara.voice_description == "A hand-written voice."

      assert {mara.voice_age, mara.voice_pitch, mara.voice_tone, mara.voice_pace} ==
               {"older", "very low", "dry", "very slow"}

      assert :counters.get(fixed_seen, 1) == 1
      # Ivy was written around Mara and differs from her on at least three traits
      assert Promptly.Analysis.VoiceDescriptions.conflicts(ep.characters) == []
    end

    test "a failed analysis changes nothing" do
      ep = analyzed_episode()
      before = Episodes.get_episode!(ep.id)

      stub(ClientMock, :chat, fn _, _, _ -> {:error, {:http, 500, "boom"}} end)
      assert {:error, {:http, 500, _}} = Pipeline.reanalyze(ep, @new)

      after_failure = Episodes.get_episode!(ep.id)
      assert after_failure.source_script == @old
      assert after_failure.title == "Old"
      assert Enum.map(after_failure.lines, & &1.id) == Enum.map(before.lines, & &1.id)
      assert Enum.map(after_failure.characters, & &1.id) == Enum.map(before.characters, & &1.id)
    end

    test "if only the voice step fails, the new script is still saved with a warning" do
      ep = analyzed_episode()

      stub(ClientMock, :chat, fn s, m, o ->
        if AIStub.voices_request?(o),
          do: {:error, {:http, 500, "boom"}},
          else: AIStub.chat(new_reply()).(s, m, o)
      end)

      assert {:ok, ep} = Pipeline.reanalyze(ep, @new)
      assert ep.title == "New"
      assert [warning] = ep.warnings
      assert warning =~ "Voice descriptions could not be written"
      assert char(ep, "Ivy").voice_age == nil
    end

    test "clears the pipeline state" do
      ep = analyzed_episode()
      {:ok, ep} = Episodes.update_episode(ep, %{pipeline: "failed", pipeline_note: "old note"})

      stub(ClientMock, :chat, AIStub.chat(new_reply()))
      assert {:ok, %{pipeline: nil, pipeline_note: nil}} = Pipeline.reanalyze(ep, @new)
    end
  end

  describe "replace_script/3" do
    test "queues the analysis with the new script" do
      ep = analyzed_episode()

      assert {:ok, %{pipeline: "running", pipeline_note: "Queued."}} =
               Pipeline.replace_script(ep.id, @new)

      assert_enqueued(worker: Worker, args: %{episode_id: ep.id, script: @new})
      # nothing changes until the job has run
      assert Episodes.get_episode!(ep.id).source_script == @old
    end

    test "rejects a blank script, unknown episodes and a busy episode" do
      ep = analyzed_episode()

      assert {:error, {:invalid, _}} = Pipeline.replace_script(ep.id, "  \n ")
      assert {:error, :not_found} = Pipeline.replace_script(0, @new)

      assert {:ok, _} = Pipeline.replace_script(ep.id, @new)
      assert Pipeline.busy?(ep.id)
      assert {:error, :already_running} = Pipeline.replace_script(ep.id, @new)
    end

    test "is refused while a render is queued" do
      ep = analyzed_episode()
      {:ok, _} = Promptly.Rendering.start_render(ep.id)
      assert_enqueued(worker: RenderWorker, args: %{episode_id: ep.id})

      assert {:error, :already_running} = Pipeline.replace_script(ep.id, @new)
    end

    test "the job analyzes the new script and carries on with the pipeline" do
      {:ok, show} = Shows.create_show(%{name: "Backyard"})
      ep = analyzed_episode(%{show_id: show.id})
      {:ok, _} = Voices.remember("Mara", show.id, "v-mara")
      {:ok, _} = Voices.remember("Ivy", show.id, "v-ivy")

      stub(ClientMock, :chat, AIStub.chat(new_reply()))
      {:ok, _} = Pipeline.replace_script(ep.id, @new, auto_render: true)

      assert :ok = perform_job(Worker, %{episode_id: ep.id, script: @new})

      ep = Episodes.get_episode!(ep.id)
      assert ep.source_script == @new
      assert ep.status == "reviewed"
      assert ep.pipeline == "running"
      assert_enqueued(worker: RenderWorker, args: %{episode_id: ep.id})
    end

    test "the job stops and waits when a character has no remembered voice" do
      ep = analyzed_episode()
      stub(ClientMock, :chat, AIStub.chat(new_reply()))
      {:ok, _} = Pipeline.replace_script(ep.id, @new)

      assert :ok = perform_job(Worker, %{episode_id: ep.id, script: @new})

      ep = Episodes.get_episode!(ep.id)
      assert ep.status == "analyzed"
      assert ep.pipeline == "waiting"
      assert ep.pipeline_note =~ "Mara"
    end

    test "a failed analysis marks the pipeline failed and keeps the old script" do
      ep = analyzed_episode()
      {:ok, _} = Pipeline.replace_script(ep.id, @new)
      stub(ClientMock, :chat, fn _, _, _ -> {:error, {:http, 500, "boom"}} end)

      assert :ok = perform_job(Worker, %{episode_id: ep.id, script: @new})

      ep = Episodes.get_episode!(ep.id)
      assert ep.pipeline == "failed"
      assert ep.pipeline_note =~ "previous script and analysis are unchanged"
      assert ep.source_script == @old
      assert ep.title == "Old"
    end
  end

  describe "edit_character/2 and save_voice_descriptions/4" do
    test "edit marks the character, trims the name and normalizes traits" do
      ep = analyzed_episode()
      mara = char(ep, "Mara")
      refute mara.edited

      assert {:ok, mara} =
               Episodes.edit_character(mara, %{
                 "name" => "  Maya ",
                 "voice_age" => " Older ",
                 "voice_pitch" => ""
               })

      assert %{name: "Maya", edited: true, voice_age: "older", voice_pitch: nil} = mara
    end

    test "names must be unique within the episode, ignoring case, and not blank" do
      ep = analyzed_episode()

      assert {:error, cs} = Episodes.edit_character(char(ep, "Mara"), %{"name" => "theo"})
      assert %{name: ["is already used by another character"]} = errors_on(cs)

      assert {:error, cs} = Episodes.edit_character(char(ep, "Mara"), %{"name" => " "})
      assert %{name: [_]} = errors_on(cs)

      assert {:ok, _} = Episodes.edit_character(char(ep, "Mara"), %{"name" => "MARA"})
    end

    test "traits must be one of the allowed values" do
      ep = analyzed_episode()
      assert {:error, cs} = Episodes.edit_character(char(ep, "Mara"), %{"voice_tone" => "loud"})
      assert %{voice_tone: [msg]} = errors_on(cs)
      assert msg =~ "warm"
    end

    test "the voice id and edited flag cannot be set through edit_character" do
      ep = analyzed_episode()

      {:ok, mara} =
        Episodes.edit_character(char(ep, "Mara"), %{"voice_id" => "evil", "description" => "d"})

      assert mara.voice_id == nil
    end

    test "locked_voices only has edited characters with all four traits" do
      ep = analyzed_episode()
      {:ok, _} = Episodes.edit_character(char(ep, "Mara"), %{"description" => "only text"})

      {:ok, _} =
        Episodes.edit_character(char(ep, "Theo"), %{"voice_pitch" => "high"})

      assert [%{name: "Mara"}, %{name: "Theo"}] =
               Episodes.locked_voices(Episodes.reload(ep))

      {:ok, _} = Episodes.edit_character(char(ep, "Theo"), %{"voice_pitch" => ""})
      assert [%{name: "Mara"}] = Episodes.locked_voices(Episodes.reload(ep))
    end

    test "save_voice_descriptions updates the voices and swaps only voice warnings" do
      ep = analyzed_episode()

      {:ok, ep} =
        Episodes.update_episode(ep, %{
          warnings: ["Script text not covered: x", "Voice descriptions: stale"]
        })

      voices = %{
        "Mara" => %{
          voice_description: "New.",
          voice_age: "adult",
          voice_pitch: "medium",
          voice_tone: "smooth",
          voice_pace: "medium"
        }
      }

      response = %{model: "m", request: %{}, raw_response: "{}", parsed: %{}}

      assert {:ok, ep} =
               Episodes.save_voice_descriptions(ep, voices, [response], [
                 "Voice descriptions: new"
               ])

      assert char(ep, "Mara").voice_description == "New."
      # Theo had no new entry and is unchanged
      assert char(ep, "Theo").voice_age == "young adult"
      assert ep.warnings == ["Script text not covered: x", "Voice descriptions: new"]
      refute char(ep, "Mara").edited
    end
  end
end
