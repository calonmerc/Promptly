defmodule Promptly.PipelineTest do
  use Promptly.DataCase

  use Oban.Testing,
    repo: Promptly.Repo,
    engine: Oban.Engines.Lite,
    notifier: Oban.Notifiers.Isolated

  import Mox

  alias Promptly.{Episodes, Library, Pipeline, Settings, Shows, Voices}
  alias Promptly.AI.ClientMock
  alias Promptly.Pipeline.Worker
  alias Promptly.Rendering.Worker, as: RenderWorker
  alias Promptly.TTS.ClientMock, as: TTSMock

  setup :verify_on_exit!

  @script File.read!(Path.expand("../support/fixtures/analysis/binoculars.txt", __DIR__))

  defp speech(c, text, gap \\ 300) do
    %{
      "kind" => "speech",
      "character" => c,
      "source_text" => text,
      "spoken_text" => text,
      "delivery" => nil,
      "gap_ms" => gap
    }
  end

  defp ai_reply(with_cue?) do
    cue = %{
      "kind" => "cue",
      "character" => nil,
      "source_text" => "music",
      "spoken_text" => nil,
      "delivery" => nil,
      "gap_ms" => 300
    }

    lines =
      [
        speech("Mara", "Okay, confession. I bought the telescope first.", 0),
        speech("Theo", "Of course you did.")
      ] ++ if(with_cue?, do: [cue], else: [])

    Jason.encode!(%{
      "title" => "Choosing First Binoculars",
      "summary" => "Binoculars first.",
      "show_notes" => "Notes.",
      "characters" => [
        %{
          "name" => "Mara",
          "description" => "host",
          "personality" => "wry",
          "voice_hint" => "warm"
        },
        %{
          "name" => "Theo",
          "description" => "host",
          "personality" => "dry",
          "voice_hint" => "low"
        }
      ],
      "lines" => lines
    })
  end

  defp stub_ai(with_cue? \\ true) do
    stub(ClientMock, :chat, fn _s, _m, _o ->
      {:ok, %{content: ai_reply(with_cue?), raw: ai_reply(with_cue?), finish_reason: "stop"}}
    end)
  end

  defp stub_voices do
    stub(TTSMock, :voices, fn _ ->
      {:ok,
       [
         %{id: "v-mara", name: "Marlowe", description: "", language: "English", audio_url: nil},
         %{id: "v-theo", name: "Dex", description: "", language: "English", audio_url: nil}
       ]}
    end)
  end

  setup do
    Voices.clear_cache()
    {:ok, _} = Settings.update(%{ai_base_url: "http://ai.test/v1", ai_model: "m"})
    {:ok, show} = Shows.create_show(%{name: "Backyard", publishable: true})
    stub_voices()
    %{show: show}
  end

  defp remember_cast(show) do
    {:ok, _} = Voices.remember("Mara", show.id, "v-mara")
    {:ok, _} = Voices.remember("Theo", show.id, "v-theo")
  end

  defp run(ep), do: perform_job(Worker, %{episode_id: ep.id})
  defp fresh(ep), do: Episodes.get_episode!(ep.id)

  test "a show with remembered voices goes from script to a queued render", %{show: show} do
    remember_cast(show)
    stub_ai()

    {:ok, ep} =
      Pipeline.submit(%{script: @script, show_id: show.id, drop_unmatched_cues: true})

    assert ep.pipeline == "running"
    assert_enqueued(worker: Worker, args: %{episode_id: ep.id})

    assert :ok = run(ep)

    ep = fresh(ep)
    assert ep.status == "reviewed"
    assert ep.pipeline == "running"
    assert Enum.all?(ep.characters, & &1.voice_id)
    assert_enqueued(worker: RenderWorker, args: %{episode_id: ep.id})

    # the cue had no clip and was dropped, not left dangling
    assert Library.unmatched_cues(ep) == []
  end

  test "stops and says who is missing when a character has no remembered voice", %{show: show} do
    {:ok, _} = Voices.remember("Mara", show.id, "v-mara")
    stub_ai(false)

    {:ok, ep} = Pipeline.submit(%{script: @script, show_id: show.id})
    run(ep)

    ep = fresh(ep)
    assert ep.status == "analyzed"
    assert ep.pipeline == "waiting"
    assert ep.pipeline_note =~ "Theo"
    refute ep.pipeline_note =~ "Mara"
    refute_enqueued(worker: RenderWorker)
  end

  test "a remembered voice that no longer exists in the Studio counts as missing", %{show: show} do
    {:ok, _} = Voices.remember("Mara", show.id, "v-mara")
    {:ok, _} = Voices.remember("Theo", show.id, "v-deleted")
    stub_ai(false)

    {:ok, ep} = Pipeline.submit(%{script: @script, show_id: show.id})
    run(ep)

    assert fresh(ep).pipeline_note =~ "Theo"
  end

  test "continue resumes after voices are assigned, without analyzing again", %{show: show} do
    stub_ai(false)
    {:ok, ep} = Pipeline.submit(%{script: @script, show_id: show.id})
    run(ep)
    assert fresh(ep).pipeline == "waiting"

    remember_cast(show)
    # a second AI call would fail this test: the analysis is already saved
    expect(ClientMock, :chat, 0, fn _, _, _ -> flunk("analyzed twice") end)

    assert {:ok, %{pipeline: "running"}} = Pipeline.continue(ep.id)
    run(ep)

    assert fresh(ep).status == "reviewed"
    assert_enqueued(worker: RenderWorker, args: %{episode_id: ep.id})
  end

  test "an unmatched cue stops the pipeline unless cues may be dropped", %{show: show} do
    remember_cast(show)
    stub_ai(true)

    {:ok, ep} = Pipeline.submit(%{script: @script, show_id: show.id})
    run(ep)

    ep = fresh(ep)
    assert ep.status == "cast"
    assert ep.pipeline == "waiting"
    assert ep.pipeline_note =~ "music"

    {:ok, _} = Pipeline.continue(ep.id, drop_unmatched_cues: true)
    run(ep)
    assert fresh(ep).status == "reviewed"
  end

  test "auto_render false stops after review", %{show: show} do
    remember_cast(show)
    stub_ai(false)

    {:ok, ep} = Pipeline.submit(%{script: @script, show_id: show.id, auto_render: false})
    run(ep)

    ep = fresh(ep)
    assert ep.status == "reviewed"
    assert ep.pipeline == "done"
    refute_enqueued(worker: RenderWorker)
  end

  test "a one-off with no remembered voices waits" do
    stub_ai(false)
    {:ok, ep} = Pipeline.submit(%{script: @script, show_id: nil})
    assert ep.one_off
    run(ep)
    assert fresh(ep).pipeline == "waiting"
  end

  test "an AI that is not configured fails with a plain note" do
    {:ok, _} = Settings.update(%{ai_model: ""})
    Promptly.Repo.update_all(Promptly.Settings.Setting, set: [ai_model: nil])

    {:ok, ep} = Pipeline.submit(%{script: @script, show_id: nil})
    run(ep)

    ep = fresh(ep)
    assert ep.pipeline == "failed"
    assert ep.pipeline_note =~ "Settings"
  end

  test "auto_publish is refused for a private show or without S3", %{show: show} do
    assert {:error, {:invalid, msg}} =
             Pipeline.submit(%{script: @script, show_id: show.id, auto_publish: true})

    assert msg =~ "S3"

    {:ok, _} =
      Settings.update(%{
        s3_endpoint: "https://s3.test",
        s3_bucket: "b",
        s3_access_key: "a",
        s3_secret_key: "s",
        s3_public_base_url: "https://cdn.test"
      })

    {:ok, private} = Shows.create_show(%{name: "Private", publishable: false})

    assert {:error, {:invalid, msg}} =
             Pipeline.submit(%{script: @script, show_id: private.id, auto_publish: true})

    assert msg =~ "private"

    assert {:ok, ep} = Pipeline.submit(%{script: @script, show_id: show.id, auto_publish: true})
    assert ep.auto_publish and ep.auto_render
  end

  test "render_finished marks the pipeline done or failed, once", %{show: show} do
    {:ok, ep} = Pipeline.submit(%{script: @script, show_id: show.id})

    assert :ok = Pipeline.render_finished(ep.id, {:error, "Out of memory"})
    ep = fresh(ep)
    assert ep.pipeline == "failed"
    assert ep.pipeline_note =~ "Out of memory"

    # later renders (a redo from the UI) don't touch a finished pipeline
    assert :ok = Pipeline.render_finished(ep.id, :ok)
    assert fresh(ep).pipeline == "failed"

    {:ok, ok_ep} = Pipeline.submit(%{script: @script, show_id: show.id})
    assert :ok = Pipeline.render_finished(ok_ep.id, :ok)
    assert fresh(ok_ep).pipeline == "done"
  end
end
