defmodule Promptly.TTS.ChunkerTest do
  use ExUnit.Case, async: true

  alias Promptly.TTS.Chunker

  test "blank text gives no chunks" do
    assert Chunker.split("") == []
    assert Chunker.split("  \n ") == []
  end

  test "short text is one chunk" do
    assert Chunker.split(" Hello there. How are you? ") == ["Hello there. How are you?"]
  end

  test "long text splits at sentence ends, every chunk within the limit, nothing lost" do
    sentence = String.duplicate("word ", 40) <> "end."
    text = Enum.map_join(1..60, " ", fn _ -> sentence end)
    assert String.length(text) > 4096

    chunks = Chunker.split(text)
    assert length(chunks) > 1
    assert Enum.all?(chunks, &(String.length(&1) <= 4096))
    assert Enum.all?(chunks, &String.ends_with?(&1, "end."))
    assert Enum.join(chunks, " ") == text
  end

  test "a custom limit and sentence boundaries" do
    assert Chunker.split("One two. Three four. Five six.", 19) == [
             "One two.",
             "Three four.",
             "Five six."
           ]

    assert Chunker.split("One two. Three four. Five six.", 28) == [
             "One two. Three four.",
             "Five six."
           ]
  end

  test "an over-long single sentence is hard-wrapped at whitespace" do
    text = String.duplicate("abcd ", 2000) |> String.trim()
    chunks = Chunker.split(text)
    assert length(chunks) == 3
    assert Enum.all?(chunks, &(String.length(&1) <= 4096))
    assert chunks |> Enum.join(" ") == text
  end

  test "an over-long unbroken word is cut at the limit" do
    chunks = Chunker.split(String.duplicate("a", 9000))
    assert Enum.map(chunks, &String.length/1) == [4096, 4096, 808]
  end

  test "short sentences before and after an over-long one stay separate chunks" do
    long = String.duplicate("x", 5000)
    chunks = Chunker.split("Hi. " <> long <> ". Bye.")
    assert Enum.all?(chunks, &(String.length(&1) <= 4096))
    assert hd(chunks) == "Hi."
    assert List.last(chunks) =~ "Bye."
  end

  test "counts codepoints, not bytes" do
    text = String.duplicate("é", 3000) <> ". " <> String.duplicate("é", 3000) <> "."
    assert [a, b] = Chunker.split(text)
    assert String.length(a) <= 4096 and String.length(b) <= 4096
  end
end
