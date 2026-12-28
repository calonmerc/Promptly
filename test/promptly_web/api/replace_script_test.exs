defmodule PromptlyWeb.Api.ReplaceScriptTest do
  use PromptlyWeb.ConnCase

  use Oban.Testing,
    repo: Promptly.Repo,
    engine: Oban.Engines.Lite,
    notifier: Oban.Notifiers.Isolated

  import Mox
  import PromptlyWeb.ApiHelpers

  alias Promptly.{AIStub, Episodes, Pipeline, Settings}
  alias Promptly.AI.ClientMock
  alias Promptly.Pipeline.Worker

  setup :verify_on_exit!

  @old "Mara: Hello there."
  @new "Mara: Welcome back."

  setup do
    {:ok, _} = Settings.update(%{ai_base_url: "http://ai.test/v1", ai_model: "m"})

    reply = fn title, text ->
      Jason.encode!(%{
        "title" => title,
        "summary" => "s",
        "show_notes" => "n",
        "characters" => [%{"name" => "Mara", "description" => "d", "personality" => "p"}],
        "lines" => [
          %{
            "kind" => "speech",
            "character" => "Mara",
            "source_text" => text,
            "spoken_text" => text,
            "delivery" => nil,
            "gap_ms" => 300
          }
        ]
      })
    end

    stub(ClientMock, :chat, AIStub.chat(reply.("Old", "Hello there.")))
    {:ok, ep} = Episodes.create_episode(%{script: @old})
    {:ok, ep} = Pipeline.reanalyze(ep, @old)
    stub(ClientMock, :chat, AIStub.chat(reply.("New", "Welcome back.")))

    %{episode: ep}
  end

  defp put_script(conn, id, body), do: api_put(conn, "/api/v1/episodes/#{id}/script", body)

  test "accepts the script, answers at once and analyzes in the background", %{
    conn: conn,
    episode: ep
  } do
    %{"data" => data} = conn |> put_script(ep.id, %{script: @new}) |> json_response(202)

    assert data["id"] == ep.id
    assert data["pipeline"] == "running"
    assert data["title"] == "Old"
    assert_enqueued(worker: Worker, args: %{episode_id: ep.id, script: @new})

    assert :ok = perform_job(Worker, %{episode_id: ep.id, script: @new})

    %{"data" => data} =
      build_conn() |> api_get("/api/v1/episodes/#{ep.id}?include=lines") |> json_response(200)

    assert data["title"] == "New"
    assert [%{"source_text" => "Welcome back."}] = data["lines"]

    assert [%{"name" => "Mara", "voice_age" => age, "voice_description" => desc}] =
             data["characters"]

    assert age in Promptly.Analysis.VoiceDescriptions.traits()[:age]
    assert is_binary(desc)
  end

  test "can set the automation flags", %{conn: conn, episode: ep} do
    %{"data" => data} =
      conn
      |> put_script(ep.id, %{script: @new, auto_render: false, drop_unmatched_cues: true})
      |> json_response(202)

    assert data["auto_render"] == false
  end

  test "unknown episode is 404", %{conn: conn} do
    conn |> put_script(999_999, %{script: @new}) |> assert_error(404, "not_found")
  end

  test "is 409 while the episode is being processed", %{conn: conn, episode: ep} do
    {:ok, _} = Pipeline.replace_script(ep.id, @new)
    conn |> put_script(ep.id, %{script: @new}) |> assert_error(409, "already_running")
  end

  test "blank or missing scripts are 422", %{conn: conn, episode: ep} do
    conn |> put_script(ep.id, %{script: ""}) |> assert_error(422, "invalid_request")
    build_conn() |> put_script(ep.id, %{}) |> assert_error(422, "invalid_request")
    build_conn() |> put_script(ep.id, %{script: "  \n "}) |> assert_error(422, "invalid")
    assert Episodes.get_episode!(ep.id).source_script == @old
  end

  test "the spec describes the endpoint", %{conn: conn} do
    doc = conn |> api_get("/api/openapi.json") |> json_response(200)
    op = doc["paths"]["/api/v1/episodes/{id}/script"]["put"]
    assert op["operationId"] == "replaceScript"
    assert Map.keys(op["responses"]) |> Enum.sort() == ["202", "404", "409", "422"]
  end
end
