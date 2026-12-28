defmodule PromptlyWeb.SettingsLiveTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mox

  alias Promptly.{AI, Settings, Storage, TTS}

  setup :verify_on_exit!

  test "renders sections, warning and footer", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/settings")
    assert has_element?(view, "#settings-form")
    assert html =~ "The owner email is visible in a public feed."
    assert has_element?(view, "#source-link[href='https://github.com/calonmerc/Promptly']")
    assert has_element?(view, "#nav-settings[aria-current=page]")
    refute html =~ "Phoenix Framework"
  end

  test "saves values and keeps secrets masked", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings")

    html =
      view
      |> form("#settings-form",
        setting: %{ai_base_url: "http://llm/v1", ai_model: "m1", ai_api_key: "sk-supersecret1234"}
      )
      |> render_submit()

    s = Settings.get()
    assert s.ai_model == "m1"
    assert s.ai_api_key == "sk-supersecret1234"
    assert html =~ "••••1234"
    refute html =~ "supersecret"

    # blank submit keeps the stored secret
    view |> form("#settings-form", setting: %{ai_model: "m2", ai_api_key: ""}) |> render_submit()
    assert Settings.get().ai_api_key == "sk-supersecret1234"
    assert Settings.get().ai_model == "m2"
  end

  test "clear removes a secret", %{conn: conn} do
    {:ok, _} = Settings.update(%{"ai_api_key" => "sk-supersecret1234"})
    {:ok, view, _} = live(conn, ~p"/settings")
    view |> element("#clear-ai_api_key") |> render_click()
    assert Settings.get().ai_api_key == nil
    refute has_element?(view, "#clear-ai_api_key")
    assert render(view) =~ "not set"
  end

  test "load models fills the datalist", %{conn: conn} do
    expect(AI.ClientMock, :models, fn _ -> {:ok, ["gpt-a", "gpt-b"]} end)
    {:ok, view, _} = live(conn, ~p"/settings")
    view |> element("#load-models") |> render_click()
    html = render_async(view)
    assert html =~ "2 models loaded"
    assert has_element?(view, "#ai-models option[value=gpt-b]")
  end

  test "AI test shows count or error", %{conn: conn} do
    expect(AI.ClientMock, :models, fn _ -> {:ok, ["a"]} end)
    expect(AI.ClientMock, :models, fn _ -> {:error, {:http, 401, "bad key"}} end)
    {:ok, view, _} = live(conn, ~p"/settings")
    view |> element("#test-ai") |> render_click()
    assert render_async(view) =~ "1 models available"
    view |> element("#test-ai") |> render_click()
    assert render_async(view) =~ "HTTP 401: bad key"
  end

  test "Studio test checks status then voices", %{conn: conn} do
    expect(TTS.ClientMock, :status, fn _ -> :ok end)
    expect(TTS.ClientMock, :voices, fn _ -> {:ok, [%{id: "1"}, %{id: "2"}, %{id: "3"}]} end)
    {:ok, view, _} = live(conn, ~p"/settings")
    view |> element("#test-studio") |> render_click()
    assert render_async(view) =~ "3 saved voices"
  end

  test "Studio test reports status failure and skips voices", %{conn: conn} do
    expect(TTS.ClientMock, :status, fn _ -> {:error, :econnrefused} end)
    {:ok, view, _} = live(conn, ~p"/settings")
    view |> element("#test-studio") |> render_click()
    assert render_async(view) =~ ":econnrefused"
  end

  test "S3 test does put, head, delete", %{conn: conn} do
    expect(Storage.ObjectStorageMock, :put, fn _, "connection-test.txt", {:binary, _}, _ ->
      :ok
    end)

    expect(Storage.ObjectStorageMock, :head, fn _, "connection-test.txt" -> {:ok, %{size: 5}} end)
    expect(Storage.ObjectStorageMock, :delete, fn _, "connection-test.txt" -> :ok end)
    {:ok, view, _} = live(conn, ~p"/settings")
    view |> element("#test-s3") |> render_click()
    assert render_async(view) =~ "all worked"
  end

  test "S3 test deletes even when head fails and shows the error", %{conn: conn} do
    expect(Storage.ObjectStorageMock, :put, fn _, _, _, _ -> :ok end)
    expect(Storage.ObjectStorageMock, :head, fn _, _ -> {:error, :not_found} end)
    expect(Storage.ObjectStorageMock, :delete, fn _, _ -> :ok end)
    {:ok, view, _} = live(conn, ~p"/settings")
    view |> element("#test-s3") |> render_click()
    assert render_async(view) =~ "HEAD failed"
  end
end
