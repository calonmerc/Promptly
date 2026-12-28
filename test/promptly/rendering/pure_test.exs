defmodule Promptly.Rendering.PureTest do
  use ExUnit.Case, async: true

  alias Promptly.Rendering.{Chunking, Cover, Pronunciation, Stitcher}

  describe "Pronunciation.apply/2" do
    test "whole words, case-insensitive" do
      assert Pronunciation.apply("Kubernetes and kubernetesque", [
               {"kubernetes", "koo-ber-NET-eez"}
             ]) ==
               "koo-ber-NET-eez and kubernetesque"
    end

    test "longest term first" do
      entries = [{"New", "noo"}, {"New York", "nyoo york"}]

      assert Pronunciation.apply("I love New York. New is short.", entries) ==
               "I love nyoo york. noo is short."
    end

    test "replacements are not rescanned and special characters are literal" do
      entries = [{"a", "b"}, {"b", "c"}, {"C++", "see plus plus"}]
      assert Pronunciation.apply("a b C++ done", entries) == "b c see plus plus done"
    end

    test "no entries leaves text alone" do
      assert Pronunciation.apply("Hello", []) == "Hello"
    end
  end

  describe "Chunking.split/2" do
    test "short text is one chunk" do
      assert Chunking.split("Hello there.") == ["Hello there."]
      assert Chunking.split("  ") == []
    end

    test "splits at sentence ends, every chunk within the limit" do
      sentence = String.duplicate("word ", 190) <> "end. "
      text = String.duplicate(sentence, 8)
      chunks = Chunking.split(text)
      assert length(chunks) >= 2
      assert Enum.all?(chunks, &(String.length(&1) <= 4096))
      assert Enum.all?(chunks, &String.ends_with?(&1, "end."))
      assert Enum.join(chunks, " ") == String.trim(text)
    end

    test "a sentence longer than the limit is cut at a space, then hard" do
      text = String.duplicate("abc ", 2000)
      chunks = Chunking.split(text)
      assert Enum.all?(chunks, &(String.length(&1) <= 4096))
      assert chunks |> Enum.join(" ") |> String.replace(~r/\s+/, " ") == String.trim(text)

      hard = String.duplicate("x", 9000)
      assert hard |> Chunking.split() |> Enum.map(&String.length/1) == [4096, 4096, 808]
    end
  end

  describe "Stitcher.timeline/1" do
    defp item(kind, dur, gap, speaker),
      do: %{kind: kind, duration_ms: dur, gap_ms: gap, speaker: speaker, path: "x"}

    test "gaps add to the previous end" do
      placed = Stitcher.timeline([item(:speech, 1000, 0, 1), item(:speech, 1000, 300, 2)])
      assert Enum.map(placed, & &1.start_ms) == [0, 1300]
    end

    test "negative gap overlaps different speakers, clamped to 600 ms" do
      placed =
        Stitcher.timeline([
          item(:speech, 2000, 0, 1),
          item(:speech, 1000, -250, 2),
          item(:speech, 1000, -3000, 1)
        ])

      assert Enum.map(placed, & &1.start_ms) == [0, 1750, 2150]
    end

    test "same speaker or no speaker gets a 150 ms gap instead of overlap" do
      placed =
        Stitcher.timeline([
          item(:speech, 1000, 0, 1),
          item(:speech, 1000, -400, 1),
          item(:cue, 500, -400, nil),
          item(:speech, 1000, -400, 2)
        ])

      assert Enum.map(placed, & &1.start_ms) == [0, 1150, 2300, 2950]
    end

    test "overlap never starts before the previous item" do
      placed = Stitcher.timeline([item(:speech, 300, 0, 1), item(:speech, 1000, -600, 2)])
      assert Enum.map(placed, & &1.start_ms) == [0, 0]
    end
  end

  test "tracks: no overlap within a track, sequential items share one track" do
    seq = Stitcher.timeline([item(:speech, 1000, 0, 1), item(:speech, 1000, 300, 2)])
    assert [[_, _]] = Stitcher.tracks(seq)

    overlapped =
      Stitcher.timeline([
        item(:speech, 2000, 0, 1),
        item(:speech, 300, -600, 2),
        item(:speech, 1000, -600, 1)
      ])

    tracks = Stitcher.tracks(overlapped)
    assert length(tracks) >= 2

    for track <- tracks, {a, b} <- Enum.zip(track, tl(track)) do
      assert a.start_ms + a.duration_ms <= b.start_ms
    end

    assert tracks |> List.flatten() |> length() == 3
  end

  test "FFmpeg.duration_ms reads WAV headers and agrees with ffprobe" do
    dir = Path.join(System.tmp_dir!(), "promptly-dur-#{System.unique_integer([:positive])}")
    wav = Promptly.AudioHelpers.wav_file(dir, "a.wav", 1234)
    assert {:ok, ms} = Promptly.Rendering.FFmpeg.duration_ms(wav)
    assert_in_delta ms, 1234, 2
    {:ok, %{"format" => %{"duration" => d}}} = Promptly.Rendering.FFmpeg.probe(wav)
    assert_in_delta ms, String.to_float(d) * 1000, 2

    junk = Path.join(dir, "junk.wav")
    File.write!(junk, "not audio")
    assert {:error, _} = Promptly.Rendering.FFmpeg.duration_ms(junk)
    File.rm_rf(dir)
  end

  test "Cover styles" do
    assert "midnight" in Cover.styles()
    assert length(Cover.styles()) >= 5
  end

  test "Cover.wrap/2 breaks words and long tokens" do
    assert Cover.wrap("one two three four", 9) == ["one two", "three", "four"]
    assert Cover.wrap("abcdefghij", 4) == ["abcd", "efgh", "ij"]
  end

  test "ffmetadata escapes special characters" do
    out = Stitcher.ffmetadata(%{title: "A=B; #1\\x", comment: "l1\nl2"})
    assert out =~ "title=A\\=B\\; \\#1\\\\x"
    assert out =~ "comment=l1\\\nl2"
  end
end
