defmodule Promptly.Rendering.CoverTest do
  use Promptly.RenderingCase

  alias Promptly.Rendering.Cover

  defp video_stream(path), do: path |> probe!() |> Map.fetch!("streams") |> hd()

  test "episode in a show: 3000x3000 JPEG without alpha", %{data_dir: dir} do
    show = insert_show(%{cover_style: "sunrise"})

    episode =
      insert_episode(%{
        show_id: show.id,
        title:
          "A very long title: with colons, 100% quotes 'and' \\ slashes that must wrap over many lines"
      })

    out = Path.join(dir, "cover.jpg")

    assert {:ok, ^out} = Cover.generate(episode, out)
    s = video_stream(out)
    assert {s["codec_name"], s["width"], s["height"]} == {"mjpeg", 3000, 3000}
    assert s["pix_fmt"] in ["yuvj420p", "yuvj444p", "yuvj422p"]
  end

  test "one-offs use the settings title and style", %{data_dir: dir} do
    {:ok, _} =
      Promptly.Settings.update(%{oneoffs_cover_style: "ember", oneoffs_title: "My One-offs"})

    episode = insert_episode(%{one_off: true})
    out = Path.join(dir, "oneoff.jpg")
    assert {:ok, _} = Cover.generate(episode, out)
    assert video_stream(out)["width"] == 3000
  end

  test "every style renders, unknown style falls back", %{data_dir: dir} do
    for style <- Cover.styles() ++ ["nonsense", nil] do
      out = Path.join(dir, "s-#{style}.jpg")
      assert {:ok, _} = Cover.render(style, "Show", "Title", out, 300)
      assert video_stream(out)["width"] == 300
    end
  end

  test "preview returns small JPEG bytes" do
    assert {:ok, <<0xFF, 0xD8, _::binary>> = bytes} = Cover.preview("forest", "Show", "Title")
    assert byte_size(bytes) > 1000
  end
end
