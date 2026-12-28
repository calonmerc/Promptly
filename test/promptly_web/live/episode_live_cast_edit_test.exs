defmodule PromptlyWeb.EpisodeLive.CastEditTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mox
  import PromptlyWeb.EpisodeUIHelpers

  alias Promptly.{AIStub, Episodes, TTS, Voices}
  alias Promptly.AI.ClientMock

  setup :verify_on_exit!

  setup do
    Voices.clear_cache()
    on_exit(&Voices.clear_cache/0)
    stub(TTS.ClientMock, :voices, fn _ -> {:ok, voices()} end)
    :ok
  end

  defp setup_episode(conn) do
    ep = analyzed_episode()
    [mara, theo] = ep.characters
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    {ep, mara, theo, view}
  end

  test "shows the voice description and traits instead of a hint", %{conn: conn} do
    {_ep, mara, _theo, view} = setup_episode(conn)

    assert render(element(view, "#character-#{mara.id}-voice")) =~ "bright, quick voice"

    assert render(element(view, "#character-#{mara.id}-traits")) =~
             "young adult · high pitch · bright · fast pace"

    refute has_element?(view, "#voice-conflicts")
  end

  test "edits a character and saves it, keeping the voice picks", %{conn: conn} do
    {ep, mara, _theo, view} = setup_episode(conn)

    view |> form("#cast-form", voices: %{"#{mara.id}" => "v2"}) |> render_change()
    view |> element("#edit-#{mara.id}") |> render_click()
    assert has_element?(view, "#edit-modal #edit-character-form")

    view
    |> form("#edit-character-form",
      character: %{
        name: "Mara Jones",
        description: "Lead host",
        personality: "Warm",
        voice_description: "Smooth and slow.",
        voice_age: "older",
        voice_pitch: "very low",
        voice_tone: "smooth",
        voice_pace: "slow"
      }
    )
    |> render_submit()

    refute has_element?(view, "#edit-modal")
    assert render(element(view, "#character-#{mara.id}")) =~ "Mara Jones"
    assert render(element(view, "#character-#{mara.id}-voice")) =~ "Smooth and slow."
    # the voice picked before editing is still selected
    assert has_element?(view, "#voice-#{mara.id} option[value=v2][selected]")

    saved = Enum.find(Episodes.get_episode!(ep.id).characters, &(&1.id == mara.id))

    assert %{name: "Mara Jones", description: "Lead host", edited: true, voice_age: "older"} =
             saved
  end

  test "cancel closes the form without saving", %{conn: conn} do
    {ep, mara, _theo, view} = setup_episode(conn)
    view |> element("#edit-#{mara.id}") |> render_click()
    view |> element("#cancel-edit") |> render_click()

    refute has_element?(view, "#edit-modal")
    saved = Enum.find(Episodes.get_episode!(ep.id).characters, &(&1.id == mara.id))
    refute saved.edited
  end

  test "a name that is already taken is refused and the form stays open", %{conn: conn} do
    {_ep, mara, _theo, view} = setup_episode(conn)
    view |> element("#edit-#{mara.id}") |> render_click()

    view |> form("#edit-character-form", character: %{name: "theo"}) |> render_submit()

    assert render(element(view, "#edit-error")) =~ "already used"
    assert has_element?(view, "#edit-modal")
  end

  test "changing a trait warns live when two voices would sound alike", %{conn: conn} do
    {_ep, mara, _theo, view} = setup_episode(conn)
    view |> element("#edit-#{mara.id}") |> render_click()
    refute has_element?(view, "#edit-conflicts")

    # Theo is older / low / gravelly / slow. Make Mara match on age, pitch and tone.
    html =
      view
      |> form("#edit-character-form",
        character: %{voice_age: "older", voice_pitch: "low", voice_tone: "gravelly"}
      )
      |> render_change()

    assert html =~ "Mara and Theo sound too alike"
    assert render(element(view, "#edit-conflicts")) =~ "differ on 1 of 4"

    html =
      view |> form("#edit-character-form", character: %{voice_age: "child"}) |> render_change()

    assert html =~ "differ on 2 of 4"

    view
    |> form("#edit-character-form", character: %{voice_pitch: "high", voice_age: "child"})
    |> render_change()

    refute has_element?(view, "#edit-conflicts")
  end

  test "a saved pair that sounds alike is flagged on the page", %{conn: conn} do
    ep = analyzed_episode()
    [mara, theo] = ep.characters

    {:ok, _} =
      Episodes.edit_character(mara, %{
        "voice_age" => theo.voice_age,
        "voice_pitch" => theo.voice_pitch,
        "voice_tone" => theo.voice_tone
      })

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    assert render(element(view, "#voice-conflicts")) =~ "Mara and Theo sound too alike"
  end

  test "warns when two speakers are given the same saved voice", %{conn: conn} do
    {_ep, mara, theo, view} = setup_episode(conn)
    refute has_element?(view, "#shared-voices")

    view
    |> form("#cast-form", voices: %{"#{mara.id}" => "v1", "#{theo.id}" => "v1"})
    |> render_change()

    assert render(element(view, "#shared-voices")) =~ "Mara and Theo have the same voice"

    view |> form("#cast-form", voices: %{"#{theo.id}" => "v2"}) |> render_change()
    refute has_element?(view, "#shared-voices")
  end

  test "rewrites the voice descriptions of every speaker", %{conn: conn} do
    configure_ai()
    {ep, mara, _theo, view} = setup_episode(conn)
    stub(ClientMock, :chat, AIStub.chat("unused"))

    view |> element("#rewrite-voices") |> render_click()
    render_async(view)

    refute has_element?(view, "#rewrite-error")
    assert render(element(view, "#character-#{mara.id}-voice")) =~ "Voice number 1."

    # the warning from the old analysis is kept; no voice warnings were added
    ep = Episodes.get_episode!(ep.id)
    assert Enum.all?(ep.characters, &String.starts_with?(&1.voice_description, "Voice number"))
    assert ep.warnings == ["Script text not covered: \"Extra\""]
  end

  test "a failed rewrite shows the error and changes nothing", %{conn: conn} do
    configure_ai()
    {_ep, mara, _theo, view} = setup_episode(conn)
    stub(ClientMock, :chat, fn _, _, _ -> {:error, {:http, 500, "boom"}} end)

    view |> element("#rewrite-voices") |> render_click()
    render_async(view)

    assert render(element(view, "#rewrite-error")) =~ "HTTP 500: boom"
    assert render(element(view, "#character-#{mara.id}-voice")) =~ "bright, quick voice"
  end
end
