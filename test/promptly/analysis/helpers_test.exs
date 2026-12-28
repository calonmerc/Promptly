defmodule Promptly.Analysis.HelpersTest do
  use ExUnit.Case, async: true

  alias Promptly.Analysis.{Chunker, Diff, Json, Schema}

  doctest Promptly.Analysis.Diff

  describe "Diff.words/2" do
    test "identical text is one :eq" do
      assert Diff.words("a b c", "a b c") == [{:eq, "a b c"}]
      refute Diff.changed?("a b c", "a b c")
    end

    test "numbers written out" do
      assert Diff.words("It's been 8 months.", "It's been eight months.") ==
               [{:eq, "It's been"}, {:del, "8"}, {:ins, "eight"}, {:eq, "months."}]
    end

    test "pure insertion, pure deletion, empty inputs" do
      assert Diff.words("a c", "a b c") == [{:eq, "a"}, {:ins, "b"}, {:eq, "c"}]
      assert Diff.words("a b c", "a c") == [{:eq, "a"}, {:del, "b"}, {:eq, "c"}]
      assert Diff.words("", "") == []
      assert Diff.words(nil, "x") == [{:ins, "x"}]
      assert Diff.words("x", "") == [{:del, "x"}]
    end

    test "reassembling gives both texts back" do
      a = "Under $100, and you'll actually use them. 10x50s"
      b = "Under one hundred dollars, and you'll actually use them. ten by fifty s"
      d = Diff.words(a, b)
      assert d |> Enum.reject(&(elem(&1, 0) == :ins)) |> Enum.map_join(" ", &elem(&1, 1)) == a
      assert d |> Enum.reject(&(elem(&1, 0) == :del)) |> Enum.map_join(" ", &elem(&1, 1)) == b
    end
  end

  describe "Json.extract/1" do
    test "plain, fenced, and surrounded by prose" do
      assert {:ok, %{"a" => 1}} = Json.extract(~s({"a": 1}))
      assert {:ok, %{"a" => 1}} = Json.extract("Here you go:\n```json\n{\"a\": 1}\n```\nEnjoy!")
      assert {:ok, %{"a" => 1}} = Json.extract("```\n{\"a\": 1}\n```")
      assert {:ok, %{"a" => "}{"}} = Json.extract(~s(Sure! {"a": "}{"} hope that helps))
    end

    test "skips a brace that is not JSON" do
      assert {:ok, %{"a" => 1}} = Json.extract(~s(use {curly} like so: {"a": 1}))
    end

    test "errors" do
      assert {:error, _} = Json.extract("no json here")
      assert {:error, _} = Json.extract(~s({"a": ))
      assert {:error, _} = Json.extract("")
    end
  end

  describe "Chunker" do
    test "short script is one chunk" do
      assert Chunker.chunks("Mara: hi\nTheo: yo\n", 1000) == ["Mara: hi\nTheo: yo"]
    end

    test "splits on speaker turns, whole turns stay together" do
      script =
        "Mara: " <>
          String.duplicate("a ", 20) <> "\nstill Mara\nTheo: " <> String.duplicate("b ", 20)

      chunks = Chunker.chunks(script, 60)
      assert length(chunks) == 2
      assert hd(chunks) =~ "still Mara"
      assert List.last(chunks) =~ "Theo:"
    end

    test "an oversized single turn is split at sentences" do
      script = String.duplicate("One two three. ", 20)
      chunks = Chunker.chunks(script, 60)
      assert length(chunks) > 1
      assert Enum.all?(chunks, &(String.length(&1) <= 60))
      assert Enum.all?(chunks, &String.ends_with?(&1, "."))
    end

    test "split/1 halves a chunk and reports indivisible text" do
      text = "Mara: one\nTheo: two\nMara: three\nTheo: four"
      assert {:ok, [a, b]} = Chunker.split(text)
      assert a <> "\n" <> b == text
      assert {:ok, [_, _]} = Chunker.split("A long one. Two sentences here.")
      assert {:error, :indivisible} = Chunker.split("Single")
    end

    test "split/1 never returns an empty half" do
      assert {:ok, [a, b]} = Chunker.split("Mara: tiny\nTheo: " <> String.duplicate("x", 500))
      assert a != "" and b != ""
    end
  end

  describe "Schema" do
    @valid %{
      "title" => "T",
      "summary" => "S",
      "show_notes" => "N",
      "characters" => [
        %{"name" => "Mara", "description" => "d", "personality" => "p", "voice_hint" => "v"}
      ],
      "lines" => [
        %{
          "kind" => "speech",
          "character" => "mara",
          "source_text" => "Hi",
          "spoken_text" => "Hi",
          "delivery" => "",
          "gap_ms" => 250
        },
        %{
          "kind" => "cue",
          "character" => "Mara",
          "source_text" => "[music]",
          "spoken_text" => "x",
          "delivery" => nil,
          "gap_ms" => 300.0
        }
      ]
    }

    test "valid reply is normalized to atom keys, canonical names, cue fields cleared" do
      assert {:ok, %{title: "T", characters: [%{name: "Mara"}], lines: [speech, cue]}} =
               Schema.validate(@valid)

      assert %{kind: :speech, character: "Mara", delivery: nil, gap_ms: 250} = speech
      assert %{kind: :cue, character: nil, spoken_text: nil, gap_ms: 300} = cue
    end

    test "json_schema is strict-mode shaped" do
      s = Schema.json_schema()
      assert s["additionalProperties"] == false
      assert Enum.sort(s["required"]) == Enum.sort(Map.keys(s["properties"]))
      line = s["properties"]["lines"]["items"]
      assert Enum.sort(line["required"]) == Enum.sort(Map.keys(line["properties"]))
    end

    test "errors are listed for the retry" do
      bad = %{
        "title" => 1,
        "characters" => [%{"description" => "no name"}],
        "lines" => [
          %{"kind" => "shout", "source_text" => "x"},
          %{
            "kind" => "speech",
            "character" => "Ghost",
            "source_text" => "x",
            "spoken_text" => "x"
          },
          %{"kind" => "speech", "character" => nil, "source_text" => "x", "spoken_text" => ""},
          "nope"
        ]
      }

      assert {:error, errors} = Schema.validate(bad)
      text = Enum.join(errors, "\n")
      assert text =~ "\"title\" must be a string"
      assert text =~ "\"summary\" is missing"
      assert text =~ "characters[0] has no name"
      assert text =~ "lines[0].kind"
      assert text =~ "lines[1].character \"Ghost\" is not listed"
      assert text =~ "lines[2].character is missing"
      assert text =~ "lines[2].spoken_text is empty"
      assert text =~ "lines[3] must be an object"
    end

    test "known names from earlier chunks are accepted" do
      data = put_in(@valid, ["characters"], [])
      assert {:error, _} = Schema.validate(data)
      assert {:ok, %{lines: [%{character: "Mara"} | _]}} = Schema.validate(data, ["Mara"])
    end

    test "non-object and empty lines" do
      assert {:error, [_]} = Schema.validate([1])
      assert {:error, errs} = Schema.validate(%{@valid | "lines" => []})
      assert "\"lines\" is empty" in errs
    end
  end
end
