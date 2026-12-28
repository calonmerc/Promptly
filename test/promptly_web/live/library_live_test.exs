defmodule PromptlyWeb.LibraryLiveTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Promptly.AudioHelpers

  alias Promptly.Library

  setup do
    dir = Path.join(System.tmp_dir!(), "promptly-lib-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    old = Application.get_env(:promptly, :data_dir)
    Application.put_env(:promptly, :data_dir, dir)

    on_exit(fn ->
      Application.put_env(:promptly, :data_dir, old)
      File.rm_rf(dir)
    end)

    :ok
  end

  defp upload(view, name, content \\ nil) do
    content = content || wav_binary(600)

    file_input(view, "#upload-form", :clip, [
      %{name: name, content: content, type: "audio/wav"}
    ])
  end

  test "renders the note, upload form and kind options", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/library")
    assert has_element?(view, "#nav-library[aria-current=page]")
    assert html =~ "No music or sound effects are bundled"
    assert has_element?(view, "#upload-form")

    for k <- ~w(intro outro sfx music),
        do: assert(has_element?(view, "#upload_kind option[value=#{k}]"))

    refute has_element?(view, "#clips [id^=clips-]:not(#clips-empty)")
  end

  test "uploads a real tone and lists it with a player", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/library")
    input = upload(view, "tone.wav")
    render_upload(input, "tone.wav")

    view
    |> form("#upload-form", upload: %{name: "Chime", kind: "sfx", cues: "chime, Ding"})
    |> render_submit()

    [clip] = Library.list_clips()
    assert clip.name == "Chime"
    assert clip.kind == "sfx"
    assert clip.cues == ["chime", "ding"]
    assert_in_delta clip.duration_ms, 600, 80
    assert File.exists?(Path.join(Promptly.Paths.dir("clips"), clip.file))

    assert has_element?(view, "#player-#{clip.id}[controls][src='/media/clips/#{clip.id}']")
    assert has_element?(view, "#kind-#{clip.id}", "sfx")
    assert has_element?(view, "#duration-#{clip.id}", "0.6 s")
    assert has_element?(view, "#cues-#{clip.id}", "[ding]")
  end

  test "name defaults to the file name and cues to the name", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/library")
    render_upload(upload(view, "music.wav"), "music.wav")
    view |> form("#upload-form", upload: %{name: "", kind: "music", cues: ""}) |> render_submit()
    [clip] = Library.list_clips()
    assert clip.name == "music"
    assert clip.cues == ["music"]
  end

  test "rejects a non-audio file with an error", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/library")

    input =
      file_input(view, "#upload-form", :clip, [
        %{name: "fake.wav", content: "this is not audio", type: "audio/wav"}
      ])

    render_upload(input, "fake.wav")

    view
    |> form("#upload-form", upload: %{name: "Fake", kind: "sfx", cues: ""})
    |> render_submit()

    assert has_element?(view, "#upload-error", "is not an audio file")
    assert Library.list_clips() == []
  end

  test "rejects an unsupported extension and a missing file", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/library")

    input =
      file_input(view, "#upload-form", :clip, [
        %{name: "x.txt", content: "hi", type: "text/plain"}
      ])

    assert {:error, [[_, :not_accepted]]} = render_upload(input, "x.txt")
    assert render(view) =~ "That is not a supported audio file type."

    view |> form("#upload-form", upload: %{name: "N", kind: "sfx", cues: ""}) |> render_submit()
    assert has_element?(view, "#upload-error", "not ready or was rejected")
    assert Library.list_clips() == []
  end

  test "submitting without a file shows an error", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/library")
    view |> form("#upload-form", upload: %{name: "N", kind: "sfx", cues: ""}) |> render_submit()
    assert has_element?(view, "#upload-error", "Choose an audio file first.")
  end

  test "rejects a duplicate name", %{conn: conn} do
    {:ok, _} = Library.create_clip(%{name: "Chime", kind: "sfx", file: "x.wav"})
    {:ok, view, _} = live(conn, ~p"/library")
    render_upload(upload(view, "a.wav"), "a.wav")

    view
    |> form("#upload-form", upload: %{name: "Chime", kind: "sfx", cues: ""})
    |> render_submit()

    assert has_element?(view, "#upload-error", "name has already been taken")
    assert length(Library.list_clips()) == 1
  end

  test "edits name, kind and cues", %{conn: conn} do
    {:ok, clip} = Library.create_clip(%{name: "Old", kind: "sfx", file: "x.wav", cues: ["old"]})
    {:ok, view, _} = live(conn, ~p"/library")

    view |> element("#edit-clip-#{clip.id}") |> render_click()
    assert has_element?(view, "#edit-form")

    view
    |> form("#edit-form", clip: %{name: "Theme", kind: "intro", cues: "theme, [Opening]"})
    |> render_submit()

    updated = Library.get_clip!(clip.id)
    assert {updated.name, updated.kind, updated.cues} == {"Theme", "intro", ["theme", "opening"]}
    refute has_element?(view, "#edit-form")
    assert has_element?(view, "#clips", "Theme")
    refute has_element?(view, "#clips", "Old")
  end

  test "edit cancel and delete", %{conn: conn} do
    {:ok, clip} = Library.create_clip(%{name: "Gone", kind: "sfx", file: "gone.wav"})
    path = Path.join(Promptly.Paths.dir("clips"), "gone.wav")
    File.write!(path, "x")
    {:ok, view, _} = live(conn, ~p"/library")

    view |> element("#edit-clip-#{clip.id}") |> render_click()
    view |> element("#edit-cancel") |> render_click()
    refute has_element?(view, "#edit-form")

    assert render(view) =~ "data-confirm"
    view |> element("#delete-clip-#{clip.id}") |> render_click()
    assert Library.list_clips() == []
    refute File.exists?(path)
    refute has_element?(view, "#clips [id^=clips-]:not(#clips-empty)")
  end
end
