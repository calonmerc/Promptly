defmodule Promptly.Rendering.StitcherTest do
  use Promptly.RenderingCase

  alias Promptly.Rendering.{Cover, Stitcher}

  setup %{data_dir: dir} do
    a = wav_file(dir, "a.wav", 1000, 440)
    b = wav_file(dir, "b.wav", 1000, 660)
    cover = Path.join(dir, "c.jpg")
    {:ok, _} = Cover.render("slate", "S", "T", cover, 200)
    {:ok, a: a, b: b, cover: cover, out: Path.join(dir, "out.mp3")}
  end

  defp it(path, gap, speaker),
    do: %{kind: :speech, path: path, duration_ms: 1000, gap_ms: gap, speaker: speaker}

  defp stitched_ms(items, cover, out) do
    placed = Stitcher.timeline(items)
    assert {:ok, _} = Stitcher.render(placed, cover, %{title: "T"}, out)
    String.to_float(probe!(out)["format"]["duration"]) * 1000
  end

  test "gap places the next line after the previous end", c do
    ms = stitched_ms([it(c.a, 0, 1), it(c.b, 500, 2)], c.cover, c.out)
    assert_in_delta ms, 2500, 80
  end

  test "different speakers overlap by the (clamped) amount", c do
    assert_in_delta stitched_ms([it(c.a, 0, 1), it(c.b, -400, 2)], c.cover, c.out), 1600, 80
    assert_in_delta stitched_ms([it(c.a, 0, 1), it(c.b, -5000, 2)], c.cover, c.out), 1400, 80
  end

  test "same speaker never overlaps", c do
    assert_in_delta stitched_ms([it(c.a, 0, 1), it(c.b, -400, 1)], c.cover, c.out), 2150, 80
  end

  test "overlapping audio is really mixed and louder-normalised", c do
    stitched_ms([it(c.a, 0, 1), it(c.b, -600, 2)], c.cover, c.out)
    assert_in_delta loudness!(c.out).lufs, -16.0, 1.0
  end

  test "nothing to stitch is a readable error", c do
    assert {:error, msg} = Stitcher.render([], c.cover, %{}, c.out)
    assert msg =~ "nothing to stitch"
  end
end
