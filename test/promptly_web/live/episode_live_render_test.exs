defmodule PromptlyWeb.EpisodeLiveRenderTest do
  use PromptlyWeb.ConnCase

  use Oban.Testing,
    repo: Promptly.Repo,
    engine: Oban.Engines.Lite,
    notifier: Oban.Notifiers.Isolated

  import Phoenix.LiveViewTest

  import Promptly.RenderingCase,
    only: [insert_episode: 1, insert_character: 3, insert_line: 3, speech: 4, insert_show: 1]

  alias Promptly.Publishing.Publication
  alias Promptly.Rendering
  alias Promptly.Rendering.{Recording, Version, Worker}
  alias Promptly.Repo

  setup do
    for {{Promptly.Rendering, :progress, _} = key, _} <- :persistent_term.get(),
        do: :persistent_term.erase(key)

    :ok
  end

  defp scenario do
    episode = insert_episode(%{title: "Choosing First Binoculars"})
    mara = insert_character(episode, "Mara", "v-mara")
    theo = insert_character(episode, "Theo", "v-theo")
    l1 = speech(episode, 1, mara, "Okay, confession.")
    l2 = speech(episode, 2, theo, "Of course you did.")
    cue = insert_line(episode, 3, %{kind: "cue", cue_name: "applause", spoken_text: nil})
    %{episode: episode, lines: [l1, l2], cue: cue}
  end

  defp recording!(line) do
    Repo.insert!(%Recording{
      line_id: line.id,
      file: "line-#{line.id}.wav",
      voice_id: "v",
      text: line.spoken_text,
      seed: 1,
      duration_ms: 500
    })
  end

  defp version!(episode, number) do
    Repo.insert!(%Version{
      episode_id: episode.id,
      number: number,
      mp3_file: "v#{number}.mp3",
      cover_file: "v#{number}.jpg",
      duration_ms: 125_000,
      size_bytes: 2_500_000
    })
  end

  defp broadcast(episode, stage, done, total, message, line_id \\ nil) do
    Phoenix.PubSub.broadcast(
      Promptly.PubSub,
      Rendering.topic(episode.id),
      {:render_progress,
       %{done: done, total: total, line_id: line_id, stage: stage, message: message}}
    )
  end

  test "shows the title, an idle panel and the layout nav", %{conn: conn} do
    %{episode: ep} = scenario()
    {:ok, view, html} = live(conn, ~p"/episodes/#{ep.id}/render")

    assert has_element?(view, "#episode-title", "Choosing First Binoculars")
    assert has_element?(view, "#generate-button:not([disabled])")
    assert has_element?(view, "#nav-episodes[aria-current=page]")
    assert has_element?(view, "#no-versions")
    assert html =~ "0 of 2 lines"
  end

  test "an unknown episode redirects home", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/episodes/999999/render")
  end

  test "Generate enqueues a render; a second press reports the conflict", %{conn: conn} do
    %{episode: ep} = scenario()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/render")

    view |> element("#generate-button") |> render_click()
    assert_enqueued(worker: Worker, args: %{episode_id: ep.id})
    assert has_element?(view, "#render-stage", "Waiting to start")
    assert has_element?(view, "#generate-button[disabled]")

    # Another tab pressed it again while the first job is waiting.
    {:ok, view2, _} = live(conn, ~p"/episodes/#{ep.id}/render")
    render_click(view2, "generate")
    assert has_element?(view2, "#render-notice", "already in progress")
    assert [_] = all_enqueued(worker: Worker)
  end

  test "live progress updates the bar, the line and finishes with the new version", %{conn: conn} do
    %{episode: ep, lines: [l1, _]} = scenario()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/render")

    broadcast(ep, :recording, 1, 2, "Recording line 2 (2 of 2)", l1.id)
    html = render(view)
    assert html =~ "1 of 2 lines"
    assert has_element?(view, "#render-stage", "Recording lines")
    assert has_element?(view, "#render-message", "Recording line 2")
    assert has_element?(view, "#render-bar[value='50']")
    assert has_element?(view, "#generate-button[disabled]")
    assert has_element?(view, "#line-#{l1.id}.border-primary")

    broadcast(ep, :stitching, 2, 2, "Stitching the episode")
    assert render(view) =~ "Stitching the episode"

    v = version!(ep, 1)
    broadcast(ep, :done, 2, 2, "Version 1 is ready")
    assert has_element?(view, "#render-stage", "Finished")
    assert has_element?(view, "#latest-audio[src='/media/versions/#{v.id}']")
    assert has_element?(view, "#latest-cover[src='/media/covers/#{v.id}']")
    assert has_element?(view, "#version-#{v.id}")
    assert has_element?(view, "#to-publish")
    assert has_element?(view, "#to-review")
  end

  test "an error shows plain text and Resume starts the render again", %{conn: conn} do
    %{episode: ep} = scenario()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/render")

    msg = "The voice server ran out of GPU memory (CUDA OOM). Finished lines are kept."
    broadcast(ep, :error, 1, 2, msg)

    assert has_element?(view, "#render-message", "ran out of GPU memory")
    assert has_element?(view, "#resume-button")
    refute has_element?(view, "#generate-button")

    view |> element("#resume-button") |> render_click()
    assert_enqueued(worker: Worker, args: %{episode_id: ep.id})
    assert has_element?(view, "#render-stage", "Waiting to start")
  end

  test "state is restored from Rendering.progress when the page opens", %{conn: conn} do
    %{episode: ep} = scenario()
    # Rendering.emit/6 stores the last payload here; the page reads it through progress/1.
    :persistent_term.put({Rendering, :progress, ep.id}, %{
      done: 1,
      total: 2,
      line_id: nil,
      stage: :recording,
      message: "Recording line 2 (2 of 2)"
    })

    # Only trusted while a render job is actually active.
    %{episode_id: ep.id}
    |> Worker.new()
    |> Ecto.Changeset.put_change(:state, "executing")
    |> Promptly.Repo.insert!()

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/render")
    assert has_element?(view, "#render-message", "Recording line 2")
  end

  test "lists lines with players, cues without, and Redo enqueues only that line", %{conn: conn} do
    %{episode: ep, lines: [l1, l2], cue: cue} = scenario()
    rec = recording!(l1)
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/render")

    assert has_element?(view, "#line-#{l1.id}", "Mara")
    assert has_element?(view, "#line-#{l1.id}", "Okay, confession.")
    assert has_element?(view, "#line-audio-#{l1.id}[src='/media/recordings/#{rec.id}']")
    assert has_element?(view, "#line-pending-#{l2.id}")
    assert has_element?(view, "#line-#{cue.id}", "applause")
    refute has_element?(view, "#redo-#{cue.id}")
    refute has_element?(view, "#line-audio-#{cue.id}")

    view |> element("#redo-#{l1.id}") |> render_click()
    assert_enqueued(worker: Worker, args: %{episode_id: ep.id, line_id: l1.id})
    assert has_element?(view, "#redo-#{l2.id}[disabled]")
  end

  test "deletes a version, but refuses a published one", %{conn: conn} do
    %{episode: ep} = scenario()
    v1 = version!(ep, 1)
    v2 = version!(ep, 2)

    Repo.insert!(%Publication{
      guid: Ecto.UUID.generate(),
      episode_id: ep.id,
      version_id: v1.id,
      audio_key: "a.mp3",
      published_at: DateTime.utc_now(:second)
    })

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/render")
    assert has_element?(view, "#version-#{v1.id}", "Published")
    assert has_element?(view, "#delete-version-#{v2.id}[data-confirm]")

    view |> element("#delete-version-#{v1.id}") |> render_click()
    assert has_element?(view, "#render-notice", "is published and cannot be deleted")
    assert Repo.get(Version, v1.id)

    view |> element("#delete-version-#{v2.id}") |> render_click()
    refute has_element?(view, "#version-#{v2.id}")
    assert has_element?(view, "#render-notice", "Version 2 deleted")
    refute Repo.get(Version, v2.id)
  end

  test "insert_show helper stays usable (episode in a show renders)", %{conn: conn} do
    show = insert_show(%{})
    ep = insert_episode(%{show_id: show.id})
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/render")
    assert has_element?(view, "#episode-title")
  end
end
