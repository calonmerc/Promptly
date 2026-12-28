defmodule PromptlyWeb.EpisodeLive.ReviewTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mox
  import PromptlyWeb.EpisodeUIHelpers

  alias Promptly.{Episodes, Library, TTS, Voices}

  setup :verify_on_exit!

  setup do
    Voices.clear_cache()
    :ok
  end

  defp lines(ep), do: Episodes.get_episode!(ep.id).lines
  defp speech(ep), do: Enum.filter(lines(ep), &(&1.kind == "speech"))

  defp clip!(name, cues \\ []) do
    {:ok, clip} =
      Library.create_clip(%{
        name: name,
        kind: "sfx",
        file: "#{name}.mp3",
        duration_ms: 1000,
        cues: cues
      })

    clip
  end

  defp change_line(view, line, attrs),
    do: view |> form("#line-form-#{line.id}", line: attrs) |> render_change()

  test "shows warnings, metadata, lines and the diff", %{conn: conn} do
    ep = analyzed_episode()
    [a, b, _] = speech(ep)
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")

    assert render(element(view, "#warnings")) =~ "not covered"
    assert has_element?(view, "#meta-title[value=Binoculars]")
    assert render(element(view, "#meta-show-notes")) =~ "Notes."

    assert has_element?(view, "#lines-#{a.id}[data-changed=true]")
    assert has_element?(view, "#line-#{a.id}-diff [data-op=del]", "$100.")
    assert has_element?(view, "#line-#{a.id}-diff [data-op=ins]", "one hundred dollars.")
    assert render(element(view, "#line-#{a.id}-source")) =~ "$100."

    assert has_element?(view, "#lines-#{b.id}[data-changed=false]")
    refute has_element?(view, "#line-#{b.id}-diff")
    assert has_element?(view, "#line-#{b.id}-gap[value='-200']")
    assert has_element?(view, "#gap-hint")
    assert has_element?(view, "#back-to-cast")
  end

  test "line edits persist immediately and survive reload", %{conn: conn} do
    ep = analyzed_episode()
    [a, b, _] = speech(ep)
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")

    change_line(view, b, %{
      id: b.id,
      character_id: a.character_id,
      spoken_text: "Of course you did.",
      delivery: "whispering",
      gap_ms: "450"
    })

    assert has_element?(view, "#save-status", "Saved")
    assert has_element?(view, "#line-#{b.id}-diff [data-op=del]")

    saved = Episodes.get_line!(b.id)
    assert saved.spoken_text == "Of course you did."
    assert saved.delivery == "whispering"
    assert saved.gap_ms == 450
    assert saved.character_id == a.character_id

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")
    assert has_element?(view, "#line-#{b.id}-gap[value='450']")
    assert has_element?(view, "#line-#{b.id}-delivery[value=whispering]")
    assert render(element(view, "#line-#{b.id}-spoken")) =~ "Of course you did."
  end

  test "episode metadata persists", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")

    view
    |> form("#meta-form", meta: %{title: "New title", summary: "S", show_notes: "N"})
    |> render_change()

    e = Episodes.get_episode!(ep.id)
    assert {e.title, e.summary, e.show_notes} == {"New title", "S", "N"}
  end

  test "add, move and delete lines", %{conn: conn} do
    ep = analyzed_episode()
    [a, b, _] = speech(ep)
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")

    view |> element("#line-#{a.id}-add") |> render_click()
    all = lines(ep)
    assert length(all) == 5
    new = Enum.at(all, 1)
    assert new.id not in [a.id, b.id]
    assert new.character_id == a.character_id
    assert has_element?(view, "#lines-#{new.id}")

    view |> element("#line-#{new.id}-down") |> render_click()
    assert Enum.at(lines(ep), 2).id == new.id

    view |> element("#line-#{new.id}-delete") |> render_click()
    refute has_element?(view, "#lines-#{new.id}")
    assert length(lines(ep)) == 4

    view |> element("#add-line-top") |> render_click()
    assert length(lines(ep)) == 5
    assert hd(lines(ep)).source_text in [nil, ""]
  end

  test "cue lines: unmatched is called out until assigned or dropped", %{conn: conn} do
    ep = analyzed_episode()
    [cue] = Enum.filter(lines(ep), &(&1.kind == "cue"))
    clip = clip!("whoosh")

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")
    assert has_element?(view, "#unmatched-cues")
    assert render(element(view, "#line-#{cue.id}-cue-name")) =~ "music"
    assert has_element?(view, "#line-#{cue.id}-cue-state", "Needs a clip")

    # continue is blocked
    view |> element("#continue") |> render_click()
    assert render(view) =~ "Assign a clip to every cue"
    assert Episodes.get_episode!(ep.id).status == "analyzed"

    change_line(view, cue, %{id: cue.id, clip_id: clip.id, gap_ms: "300"})
    refute has_element?(view, "#unmatched-cues")
    assert has_element?(view, "#line-#{cue.id}-cue-state", "whoosh")
    assert Episodes.get_line!(cue.id).clip_id == clip.id
    assert {:clip, _} = Library.remembered_cue("music", nil)

    # "Automatic" clears the line's own clip; the remembered choice still applies
    change_line(view, cue, %{id: cue.id, clip_id: "", gap_ms: "300"})
    assert Episodes.get_line!(cue.id).clip_id == nil
    refute has_element?(view, "#unmatched-cues")
    assert has_element?(view, "#line-#{cue.id}-cue-state", "whoosh")

    view |> element("#line-#{cue.id}-drop") |> render_click()
    refute has_element?(view, "#unmatched-cues")
    assert has_element?(view, "#line-#{cue.id}-cue-state", "Dropped")
    assert Library.remembered_cue("music", nil) == :drop
  end

  test "cues are auto-assigned from clips with matching cue names", %{conn: conn} do
    clip = clip!("theme", ["music"])
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")
    refute has_element?(view, "#unmatched-cues")
    [cue] = Enum.filter(lines(ep), &(&1.kind == "cue"))
    assert cue.clip_id == clip.id
    assert has_element?(view, "#line-#{cue.id}-clip option[value='#{clip.id}'][selected]")
  end

  test "preview voice synthesizes the line with its delivery", %{conn: conn} do
    ep = analyzed_episode()
    [a, b, _] = speech(ep)
    {:ok, _} = Episodes.set_character_voice(Episodes.get_line!(b.id).character, "v2")

    parent = self()

    expect(TTS.ClientMock, :speak, fn _, req ->
      assert req.voice == "v2"
      assert req.input == b.spoken_text
      assert req.instructions == "laughing"
      send(parent, {:speaking, self()})

      receive do
        :go -> {:ok, "RIFFline"}
      end
    end)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")
    view |> element("#line-#{b.id}-preview") |> render_click()
    assert has_element?(view, "#line-#{b.id}-preview[disabled]")
    assert_receive {:speaking, task}
    send(task, :go)
    render_async(view)
    refute has_element?(view, "#line-#{b.id}-preview[disabled]")
    expected = "data:audio/wav;base64," <> Base.encode64("RIFFline")
    assert has_element?(view, "#preview-player audio[src='#{expected}']")

    # a character without a voice cannot be previewed
    view |> element("#line-#{a.id}-preview") |> render_click()
    assert render(view) =~ "Cast a voice"
  end

  test "continue marks the episode reviewed and goes to render", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, _} = Library.remember_cue("music", nil, :drop)
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/review")
    refute has_element?(view, "#unmatched-cues")
    view |> element("#continue") |> render_click()
    assert_redirect(view, ~p"/episodes/#{ep.id}/render")
    assert Episodes.get_episode!(ep.id).status == "reviewed"
  end

  test "unknown episode redirects home", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/episodes/999999/review")
  end
end
