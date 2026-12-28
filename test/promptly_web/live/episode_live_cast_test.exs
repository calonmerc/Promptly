defmodule PromptlyWeb.EpisodeLive.CastTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mox
  import PromptlyWeb.EpisodeUIHelpers

  alias Promptly.{Episodes, TTS, Voices}

  setup :verify_on_exit!

  setup do
    Voices.clear_cache()
    on_exit(&Voices.clear_cache/0)
    :ok
  end

  defp stub_voices, do: stub(TTS.ClientMock, :voices, fn _ -> {:ok, voices()} end)

  defp chars(episode), do: Episodes.get_episode!(episode.id).characters

  test "shows each character with description, personality and voice", %{conn: conn} do
    stub_voices()
    ep = analyzed_episode()
    [mara, _] = chars(ep)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    assert render(element(view, "#character-#{mara.id}")) =~ "Co-host"
    assert render(element(view, "#character-#{mara.id}-personality")) =~ "Curious"
    assert render(element(view, "#character-#{mara.id}-voice")) =~ "bright, quick"
    assert has_element?(view, "#voice-#{mara.id} option[value=v2]", "Dry")
  end

  test "preselects remembered voices", %{conn: conn} do
    stub_voices()
    show = show!()
    ep = analyzed_episode(%{show_id: show.id})
    [mara, theo] = chars(ep)
    {:ok, _} = Voices.remember("Mara", show.id, "v2")

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    assert has_element?(view, "#voice-#{mara.id} option[value=v2][selected]")
    refute has_element?(view, "#voice-#{theo.id} option[selected]")
  end

  test "Studio unreachable shows an error with refresh", %{conn: conn} do
    {:ok, up} = Agent.start_link(fn -> false end)

    stub(TTS.ClientMock, :voices, fn _ ->
      if Agent.get(up, & &1), do: {:ok, voices()}, else: {:error, {:transport, :econnrefused}}
    end)

    ep = analyzed_episode()
    [mara, _] = chars(ep)
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    assert render(element(view, "#voices-error")) =~ "Could not connect"

    Agent.update(up, fn _ -> true end)
    view |> element("#refresh-voices") |> render_click()
    refute has_element?(view, "#voices-error")
    assert has_element?(view, "#voice-#{mara.id} option[value=v1]")
  end

  test "preview plays a real line as an audio data URL", %{conn: conn} do
    stub_voices()
    ep = analyzed_episode()
    [mara, _] = chars(ep)

    parent = self()

    expect(TTS.ClientMock, :speak, fn _, req ->
      assert req.voice == "v1"
      assert req.input == "I bought it for one hundred dollars."
      send(parent, {:speaking, self()})

      receive do
        :go -> {:ok, "RIFFfake"}
      end
    end)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    view |> form("#cast-form", voices: %{"#{mara.id}" => "v1"}) |> render_change()
    view |> element("#preview-#{mara.id}") |> render_click()
    assert has_element?(view, "#preview-#{mara.id}[disabled]")
    assert render(view) =~ "loading-spinner"
    assert_receive {:speaking, task}
    send(task, :go)
    render_async(view)

    expected = "data:audio/wav;base64," <> Base.encode64("RIFFfake")
    assert has_element?(view, "audio[src='#{expected}']")
    refute has_element?(view, "#preview-#{mara.id}[disabled]")
  end

  test "preview without a voice or failing shows an inline message", %{conn: conn} do
    stub_voices()
    ep = analyzed_episode()
    [mara, _] = chars(ep)
    expect(TTS.ClientMock, :speak, fn _, _ -> {:error, {:rate_limited, 3}} end)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    view |> element("#preview-#{mara.id}") |> render_click()
    assert render(element(view, "#preview-error-#{mara.id}")) =~ "Pick a voice first"

    view |> form("#cast-form", voices: %{"#{mara.id}" => "v1"}) |> render_change()
    view |> element("#preview-#{mara.id}") |> render_click()
    render_async(view)
    assert render(element(view, "#preview-error-#{mara.id}")) =~ "Try again in 3 s"
  end

  test "delivery notes toggle is saved per voice", %{conn: conn} do
    stub_voices()
    ep = analyzed_episode()
    [mara, _] = chars(ep)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    refute has_element?(view, "#notes-#{mara.id}")
    view |> form("#cast-form", voices: %{"#{mara.id}" => "v1"}) |> render_change()
    assert has_element?(view, "#notes-#{mara.id}[checked]")

    view |> element("#notes-#{mara.id}") |> render_click()
    refute Voices.instructions_enabled?("v1")
    refute has_element?(view, "#notes-#{mara.id}[checked]")
  end

  test "continue needs a voice for every speaking character", %{conn: conn} do
    stub_voices()
    ep = analyzed_episode()
    [mara, _theo] = chars(ep)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    view |> form("#cast-form", voices: %{"#{mara.id}" => "v1"}) |> render_submit()
    assert render(element(view, "#continue-error")) =~ "Theo"
    assert Episodes.get_episode!(ep.id).status == "analyzed"
  end

  test "continue saves voices, remembers them and goes to review", %{conn: conn} do
    stub_voices()
    show = show!()
    ep = analyzed_episode(%{show_id: show.id})
    [mara, theo] = chars(ep)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")

    view
    |> form("#cast-form", voices: %{"#{mara.id}" => "v1", "#{theo.id}" => "v2"})
    |> render_submit()
    |> follow_redirect_path(~p"/episodes/#{ep.id}/review")

    ep = Episodes.get_episode!(ep.id)
    assert ep.status == "cast"
    assert Enum.map(ep.characters, & &1.voice_id) == ["v1", "v2"]
    assert Voices.remembered_voice("theo", show.id) == "v2"
    assert Voices.remembered_voice("Mara", nil) == "v1"

    # survives a remount
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/cast")
    assert has_element?(view, "#voice-#{theo.id} option[value=v2][selected]")
  end

  defp follow_redirect_path(result, path) do
    assert {:error, {:live_redirect, %{to: ^path}}} = result
  end

  test "unknown episode redirects home", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/episodes/999999/cast")
  end
end
