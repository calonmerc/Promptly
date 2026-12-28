defmodule PromptlyWeb.EpisodeLive.NewTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mox
  import PromptlyWeb.EpisodeUIHelpers

  alias Promptly.{AI, Episodes}

  setup :verify_on_exit!

  @script "Mara: Hello there, friend.\nTheo: Hi."

  defp reply do
    Jason.encode!(%{
      "title" => "Greetings",
      "summary" => "Two people say hi.",
      "show_notes" => "Hi.",
      "characters" => [
        %{"name" => "Mara", "description" => "d", "personality" => "p"},
        %{"name" => "Theo", "description" => "d", "personality" => "p"}
      ],
      "lines" => [
        %{
          "kind" => "speech",
          "character" => "Mara",
          "source_text" => "Hello there, friend.",
          "spoken_text" => "Hello there, friend.",
          "delivery" => nil,
          "gap_ms" => 0
        },
        %{
          "kind" => "speech",
          "character" => "Theo",
          "source_text" => "Hi.",
          "spoken_text" => "Hi.",
          "delivery" => nil,
          "gap_ms" => 300
        }
      ]
    })
  end

  test "renders the form with shows", %{conn: conn} do
    show = show!()
    {:ok, view, _} = live(conn, ~p"/episodes/new")
    assert has_element?(view, "#new-episode-form")
    assert has_element?(view, "#episode-script")
    assert has_element?(view, "#episode-show option", "One-off")
    assert has_element?(view, "#episode-show option[value='#{show.id}']")
  end

  test "analyzes, creates the episode and goes to cast", %{conn: conn} do
    configure_ai()
    show = show!()

    parent = self()

    stub(AI.ClientMock, :chat, fn s, m, o ->
      if Promptly.AIStub.voices_request?(o) do
        Promptly.AIStub.chat(reply()).(s, m, o)
      else
        send(parent, {:analyzing, self()})

        receive do
          :go -> {:ok, %{content: reply(), raw: "{}", finish_reason: "stop"}}
        end
      end
    end)

    {:ok, view, _} = live(conn, ~p"/episodes/new")

    view
    |> form("#new-episode-form", episode: %{script: @script, show_id: show.id})
    |> render_submit()

    assert_receive {:analyzing, task}
    assert has_element?(view, "#analyze-busy")
    assert has_element?(view, "#analyze-button[disabled]")
    send(task, :go)
    {path, _flash} = assert_redirect(view, 1000)
    [episode] = Episodes.list_episodes()
    assert path == ~p"/episodes/#{episode.id}/cast"
    episode = Episodes.get_episode!(episode.id)
    assert episode.title == "Greetings"
    assert episode.status == "analyzed"
    assert episode.show_id == show.id
    assert episode.number == 1
    assert length(episode.lines) == 2
    assert Enum.map(episode.characters, & &1.name) == ["Mara", "Theo"]
  end

  test "AI not configured links to settings and keeps the script", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/episodes/new")

    view |> form("#new-episode-form", episode: %{script: @script}) |> render_submit()
    render_async(view)

    assert has_element?(view, "#analyze-error #settings-link[href='/settings']")
    assert render(element(view, "#episode-script")) =~ "Hello there, friend."
    assert Episodes.list_episodes() == []
  end

  test "analysis failure shows the error and keeps the script", %{conn: conn} do
    configure_ai()
    expect(AI.ClientMock, :chat, fn _, _, _ -> {:error, {:http, 500, "boom"}} end)

    {:ok, view, _} = live(conn, ~p"/episodes/new")
    view |> form("#new-episode-form", episode: %{script: @script}) |> render_submit()
    render_async(view)

    assert render(element(view, "#analyze-error")) =~ "HTTP 500: boom"
    assert render(element(view, "#episode-script")) =~ "Hello there, friend."
    refute has_element?(view, "#analyze-busy")
    assert Episodes.list_episodes() == []
  end

  test "empty script is rejected without calling the AI", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/episodes/new")
    view |> form("#new-episode-form", episode: %{script: "  "}) |> render_submit()
    assert render(element(view, "#analyze-error")) =~ "Paste a script first"
  end
end
