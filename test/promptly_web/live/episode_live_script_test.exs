defmodule PromptlyWeb.EpisodeLive.ScriptTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mox
  import PromptlyWeb.EpisodeUIHelpers

  alias Promptly.{AIStub, Episodes, Pipeline}
  alias Promptly.AI.ClientMock

  setup :verify_on_exit!

  @new "Mara: Welcome back.\nIvy: Glad to be here."

  defp new_reply do
    speech = fn c, text ->
      %{
        "kind" => "speech",
        "character" => c,
        "source_text" => text,
        "spoken_text" => text,
        "delivery" => nil,
        "gap_ms" => 300
      }
    end

    Jason.encode!(%{
      "title" => "Fresh",
      "summary" => "s",
      "show_notes" => "n",
      "characters" => [
        %{"name" => "Mara", "description" => "AI Mara", "personality" => "p"},
        %{"name" => "Ivy", "description" => "AI Ivy", "personality" => "p"}
      ],
      "lines" => [speech.("Mara", "Welcome back."), speech.("Ivy", "Glad to be here.")]
    })
  end

  test "shows the current script and what will be replaced", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/script")

    assert render(element(view, "#episode-script")) =~ "I bought it for $100."
    assert render(element(view, "#replace-warning")) =~ "recordings"
    assert has_element?(view, "#replace-button")
  end

  test "an unknown episode redirects", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/episodes/999999/script")
  end

  test "replaces the script, re-analyzes and goes to the cast page", %{conn: conn} do
    configure_ai()
    ep = analyzed_episode()
    [mara, _theo] = ep.characters
    {:ok, _} = Episodes.set_character_voice(mara, "v1")
    parent = self()

    stub(ClientMock, :chat, fn s, m, o ->
      if AIStub.voices_request?(o) do
        AIStub.chat(new_reply()).(s, m, o)
      else
        send(parent, {:analyzing, self()})

        receive do
          :go -> AIStub.chat(new_reply()).(s, m, o)
        end
      end
    end)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/script")

    view |> form("#replace-script-form", episode: %{script: @new}) |> render_submit()

    assert_receive {:analyzing, task}
    assert has_element?(view, "#replace-busy")
    assert has_element?(view, "#replace-button[disabled]")
    # nothing has changed while the AI is working
    assert Episodes.get_episode!(ep.id).title == "Binoculars"
    send(task, :go)

    {path, _flash} = assert_redirect(view, 1000)
    assert path == ~p"/episodes/#{ep.id}/cast"

    ep = Episodes.get_episode!(ep.id)
    assert ep.source_script == @new
    assert ep.title == "Fresh"
    assert ep.status == "analyzed"
    assert Enum.map(ep.lines, & &1.source_text) == ["Welcome back.", "Glad to be here."]
    assert Enum.find(ep.characters, &(&1.name == "Mara")).voice_id == "v1"
    assert Enum.all?(ep.characters, & &1.voice_description)
  end

  test "a failed analysis keeps everything and shows the error", %{conn: conn} do
    configure_ai()
    ep = analyzed_episode()
    stub(ClientMock, :chat, fn _, _, _ -> {:error, {:http, 500, "boom"}} end)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/script")
    view |> form("#replace-script-form", episode: %{script: @new}) |> render_submit()
    render_async(view)

    assert render(element(view, "#replace-error")) =~ "HTTP 500: boom"
    assert render(element(view, "#episode-script")) =~ "Welcome back."
    refute has_element?(view, "#replace-busy")

    same = Episodes.get_episode!(ep.id)
    assert same.title == "Binoculars"
    assert same.source_script == ep.source_script
  end

  test "an empty script and an unconfigured AI are reported without a request", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/script")

    view |> form("#replace-script-form", episode: %{script: "  "}) |> render_submit()
    assert render(element(view, "#replace-error")) =~ "Paste a script first"

    view |> form("#replace-script-form", episode: %{script: @new}) |> render_submit()
    render_async(view)
    assert has_element?(view, "#replace-error a[href='/settings']")
  end

  test "is refused while the episode is being processed", %{conn: conn} do
    configure_ai()
    ep = analyzed_episode()
    {:ok, _} = Pipeline.replace_script(ep.id, @new)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/script")
    view |> form("#replace-script-form", episode: %{script: @new}) |> render_submit()

    assert render(element(view, "#replace-error")) =~ "being processed"
    refute has_element?(view, "#replace-busy")
  end

  test "the cast page links here", %{conn: conn} do
    stub(Promptly.TTS.ClientMock, :voices, fn _ -> {:ok, voices()} end)
    Promptly.Voices.clear_cache()
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    assert has_element?(view, "#replace-script-link[href='/episodes/#{ep.id}/script']")
  end
end
