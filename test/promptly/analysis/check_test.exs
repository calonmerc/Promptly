defmodule Promptly.Analysis.CheckTest do
  use ExUnit.Case, async: true

  alias Promptly.Analysis.{Check, Coverage}

  defp speech(char, source, spoken \\ nil, gap \\ 300) do
    %{
      kind: :speech,
      character: char,
      source_text: source,
      spoken_text: spoken || source,
      delivery: nil,
      gap_ms: gap
    }
  end

  defp cue(name),
    do: %{
      kind: :cue,
      character: nil,
      source_text: name,
      spoken_text: nil,
      delivery: nil,
      gap_ms: 300
    }

  @script "Intro text.\nMara: Hello there.\nTheo: Hi,\n  how are you?\n[music]\nMara: Fine."

  test "lines are located, whitespace differences are tolerated and source_text is repaired" do
    lines = [
      speech("Mara", "Hello there."),
      speech("Theo", "Hi, how are you?"),
      cue("music"),
      speech("Mara", "Fine.")
    ]

    r = Check.run(@script, lines, ["Mara", "Theo"])
    assert r.warnings == []

    assert Enum.map(r.lines, & &1.source_text) == [
             "Hello there.",
             "Hi,\n  how are you?",
             "music",
             "Fine."
           ]

    assert Enum.all?(r.coverage, &(&1.type == :note))
    assert Enum.any?(r.coverage, &(&1.reason == :lead_in and &1.text == "Intro text."))
    assert Enum.any?(r.coverage, &(&1.reason == :speaker_label and &1.text == "Mara:"))
  end

  test "invented and out-of-order lines are dropped with a warning" do
    lines = [
      speech("Theo", "Hi,\n  how are you?"),
      speech("Mara", "Hello there."),
      speech("Mara", "Something never said."),
      cue("applause"),
      speech("Mara", "Fine.")
    ]

    r = Check.run(@script, lines, ["Mara", "Theo"])
    assert Enum.map(r.lines, & &1.source_text) == ["Hi,\n  how are you?", "Fine."]
    assert Enum.any?(r.warnings, &(&1 =~ "out of order" and &1 =~ "Hello there."))
    assert Enum.any?(r.warnings, &(&1 =~ "not in the script" and &1 =~ "Something never said."))
    assert Enum.any?(r.warnings, &(&1 =~ "(cue) is not in the script" and &1 =~ "applause"))
  end

  test "uncovered dialogue is reported as missing, not as a note" do
    r =
      Check.run(@script, [speech("Mara", "Hello there."), speech("Mara", "Fine.")], [
        "Mara",
        "Theo"
      ])

    assert Enum.any?(r.warnings, &(&1 =~ "not covered" and &1 =~ "Theo: Hi,"))
    assert Enum.any?(r.coverage, &(&1.type == :missing))
    # the dropped cue shows up too
    assert Enum.any?(r.coverage, &(&1.text == "[music]" and &1.reason == :stage_direction))
  end

  test "gap_ms is clamped; overlap only between different speakers" do
    script = "A: one\nB: two\nB: three\nA: four"

    lines = [
      speech("A", "one", nil, -500),
      speech("B", "two", nil, -900),
      speech("B", "three", nil, -100),
      speech("A", "four", nil, 99_999)
    ]

    r = Check.run(script, lines, ["A", "B"])
    assert Enum.map(r.lines, & &1.gap_ms) == [0, -600, 0, 3000]
  end

  test "coverage report classifies labels, stage directions, lead-in and missing text" do
    script =
      "Welcome to the show.\n**Mara** (excited): Hi!\nTheo: *laughs* Oh no.\nThanks for listening."

    spans = [{start(script, "Hi!"), 3}, {start(script, "Oh no."), 6}]
    report = Coverage.report(script, spans, ["Mara", "Theo"])

    assert %{type: :note, reason: :lead_in} =
             Enum.find(report, &(&1.text == "Welcome to the show."))

    assert Enum.any?(report, &(&1.reason == :speaker_label and &1.text =~ "Mara"))
    assert Enum.any?(report, &(&1.reason == :stage_direction and &1.text == "*laughs*"))

    assert [%{type: :missing, text: "Thanks for listening."}] =
             Enum.filter(report, &(&1.type == :missing))
  end

  test "a dropped first labelled line is not hidden as lead-in" do
    script = "Intro.\nMara: First line.\nTheo: Second."
    report = Coverage.report(script, [{start(script, "Second."), 7}], ["Mara", "Theo"])
    assert Enum.any?(report, &(&1.type == :missing and &1.text == "Mara: First line."))
    assert Enum.any?(report, &(&1.reason == :lead_in and &1.text == "Intro."))
  end

  defp start(script, part), do: elem(:binary.match(script, part), 0)

  describe "wording_warnings/2" do
    test "expansion and respelling are fine" do
      for {src, spoken} <- [
            {"It's been 8 months.", "It's been eight months."},
            {"Under $100, and you'll go.", "Under one hundred dollars, and you'll go."},
            {"What does 10x50 even mean?", "What does ten by fifty even mean?"},
            {"Ask Dr. Smith about NASA.", "Ask Doctor Smith about N A S A."},
            {"A well-known fact.", "A well known fact."},
            {"Uh... okay.", "Uh... okay,"}
          ] do
        assert Check.wording_warnings(speech("A", src, spoken), 1) == [], inspect({src, spoken})
      end
    end

    test "added, dropped and changed words are flagged" do
      assert [w] = Check.wording_warnings(speech("A", "Uh... what is it?", "what is it?"), 2)
      assert w =~ "Line 2" and w =~ ~s(drops "Uh")

      assert [w] = Check.wording_warnings(speech("A", "what is it?", "well what is it?"), 1)
      assert w =~ ~s(adds "well")

      assert [w] =
               Check.wording_warnings(speech("A", "I really like it.", "I quite enjoy it."), 1)

      assert w =~ ~s(changes "really like" to "quite enjoy")
    end

    test "wildly different lengths are flagged" do
      long = Enum.join(1..40, " ")
      ws = Check.wording_warnings(speech("A", "one two three four five six", "one 2"), 1)
      assert Enum.any?(ws, &(&1 =~ "far fewer"))
      ws = Check.wording_warnings(speech("A", "x 1", long), 1)
      assert Enum.any?(ws, &(&1 =~ "far more"))
    end

    test "cues are never checked" do
      assert Check.wording_warnings(cue("music"), 1) == []
    end
  end
end
