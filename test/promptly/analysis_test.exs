defmodule Promptly.AnalysisTest do
  use ExUnit.Case, async: true

  import Mox

  alias Promptly.Analysis
  alias Promptly.AI.ClientMock
  alias Promptly.Settings.Setting

  setup :verify_on_exit!

  @script File.read!(Path.expand("../support/fixtures/analysis/binoculars.txt", __DIR__))
  @settings %Setting{ai_base_url: "http://ai.test/v1", ai_api_key: "k", ai_model: "test-model"}

  @characters [
    %{
      "name" => "Mara",
      "description" => "Co-host who bought a telescope first.",
      "personality" => "Self-deprecating, curious",
      "voice_hint" => "warm, mid-pitched, relaxed"
    },
    %{
      "name" => "Theo",
      "description" => "Experienced co-host.",
      "personality" => "Dry, helpful",
      "voice_hint" => "lower, calm, teasing"
    }
  ]

  defp sp(char, source, spoken \\ nil, delivery \\ nil, gap \\ 300) do
    %{
      "kind" => "speech",
      "character" => char,
      "source_text" => source,
      "spoken_text" => spoken || source,
      "delivery" => delivery,
      "gap_ms" => gap
    }
  end

  defp music do
    %{
      "kind" => "cue",
      "character" => nil,
      "source_text" => "music",
      "spoken_text" => nil,
      "delivery" => nil,
      "gap_ms" => 400
    }
  end

  defp all_lines do
    [
      sp("Mara", "Okay, confession. I bought the telescope first.", nil, nil, 0),
      sp("Theo", "Of course you did.", nil, "laughing", -200),
      sp(
        "Mara",
        "It's been in the closet for 8 months.",
        "It's been in the closet for eight months."
      ),
      sp("Theo", "Right.", nil, nil, 200),
      sp("Mara", "So what should I have done?"),
      sp(
        "Theo",
        "Binoculars. 10x50s. Under $100, and you'll actually use them.",
        "Binoculars. Ten by fifty s. Under one hundred dollars, and you'll actually use them."
      ),
      music(),
      sp("Mara", "Uh... what does 10x50 even mean?", "Uh... what does ten by fifty even mean?"),
      sp("Theo", "Ten times magnification, fifty millimeter lenses.")
    ]
  end

  defp reply(lines \\ all_lines(), characters \\ @characters) do
    Jason.encode!(%{
      "title" => "Choosing First Binoculars",
      "summary" => "Mara admits she bought a telescope first; Theo recommends binoculars.",
      "show_notes" => "Backyard astronomy: first binoculars, 10x50, under $100.",
      "characters" => characters,
      "lines" => lines
    })
  end

  defp ok(content, finish \\ "stop"),
    do:
      {:ok,
       %{content: content, raw: Jason.encode!(%{"content" => content}), finish_reason: finish}}

  describe "fixture script" do
    test "produces the expected lines with no warnings" do
      expect(ClientMock, :chat, fn %Setting{ai_model: "test-model"}, messages, opts ->
        assert opts[:format] == :json_schema
        assert is_map(opts[:schema])
        assert [%{role: "system"}, %{role: "user", content: user}] = messages
        assert user =~ "I bought the telescope first."
        ok(reply())
      end)

      assert {:ok, r} = Analysis.analyze(@script, settings: @settings)

      assert r.title == "Choosing First Binoculars"
      assert r.warnings == []
      assert [%{name: "Mara", voice_hint: "warm" <> _}, %{name: "Theo"}] = r.characters
      assert length(r.lines) == 9

      # the first sentence is not spoken
      refute Enum.any?(r.lines, &(&1.source_text =~ "host a show"))
      refute Enum.any?(r.lines, &((&1.spoken_text || "") =~ "host a show"))

      # "(laughing)" is a delivery note, not text
      theo = Enum.at(r.lines, 1)
      assert %{character: "Theo", delivery: "laughing", source_text: "Of course you did."} = theo
      refute theo.spoken_text =~ "laughing"

      # [music] is a cue
      assert %{kind: :cue, character: nil, source_text: "music", spoken_text: nil} =
               Enum.at(r.lines, 6)

      # numbers are written out in spoken_text only
      eight = Enum.at(r.lines, 2)
      assert eight.source_text =~ "8 months"
      assert eight.spoken_text =~ "eight months"
      refute eight.spoken_text =~ "8"

      binoculars = Enum.at(r.lines, 5)
      assert binoculars.source_text =~ "10x50s" and binoculars.source_text =~ "$100"
      assert binoculars.spoken_text =~ ~r/ten by fifty s/i
      assert binoculars.spoken_text =~ "one hundred dollars"
      refute binoculars.spoken_text =~ ~r/[0-9$]/

      # every source_text is in the script; the filler stays
      for %{kind: :speech, source_text: s} <- r.lines, do: assert(@script =~ s)
      assert Enum.at(r.lines, 7).spoken_text =~ "Uh..."

      # first line has no pause; overlap only where speakers differ
      assert Enum.map(r.lines, & &1.gap_ms) == [0, -200, 300, 200, 300, 300, 400, 300, 300]

      # leftovers (labels, "(laughing)", lead-in) are reported as notes, not errors
      assert Enum.all?(r.coverage, &(&1.type == :note))
      reasons = r.coverage |> Enum.map(& &1.reason) |> Enum.uniq() |> Enum.sort()
      assert reasons == [:lead_in, :speaker_label, :stage_direction]

      # request/response stored for ai_responses
      assert [%{model: "test-model", request: req, raw_response: raw, parsed: parsed}] =
               r.responses

      assert req.format == :json_schema and length(req.messages) == 2
      assert is_binary(raw)
      assert parsed["title"] == "Choosing First Binoculars"
      refute inspect(r.responses) =~ ~s("k")
    end

    test "the system prompt carries every rule from the plan" do
      expect(ClientMock, :chat, fn _, [%{content: system}, _], _ ->
        for phrase <- [
              "EXACTLY",
              "NEVER add words, drop words, reorder words or paraphrase",
              "fillers",
              "never spoken",
              "delivery",
              "\"cue\"",
              "context only",
              "-600",
              "3000",
              "150 to 500",
              "single speaker",
              "natural paragraph or sentence breaks"
            ] do
          assert system =~ phrase, "system prompt is missing #{inspect(phrase)}"
        end

        ok(reply())
      end)

      assert {:ok, _} = Analysis.analyze(@script, settings: @settings)
    end
  end

  describe "code checks do not trust the model" do
    test "a dropped line is reported" do
      lines = List.delete_at(all_lines(), 3)
      expect(ClientMock, :chat, fn _, _, _ -> ok(reply(lines)) end)

      assert {:ok, r} = Analysis.analyze(@script, settings: @settings)
      assert length(r.lines) == 8
      assert [w] = r.warnings
      assert w =~ "not covered" and w =~ "Theo: Right."

      assert [%{type: :missing, text: "Theo: Right."}] =
               Enum.filter(r.coverage, &(&1.type == :missing))
    end

    test "invented and reordered lines are dropped with warnings" do
      lines = all_lines() ++ [sp("Mara", "Bonus line the script never had.")]
      lines = List.insert_at(lines, 1, sp("Mara", "Hello everybody!"))
      expect(ClientMock, :chat, fn _, _, _ -> ok(reply(lines)) end)

      assert {:ok, r} = Analysis.analyze(@script, settings: @settings)
      assert length(r.lines) == 9
      assert Enum.any?(r.warnings, &(&1 =~ "Hello everybody!"))
      assert Enum.any?(r.warnings, &(&1 =~ "Bonus line"))
    end

    test "a model that paraphrases gets a warning" do
      lines =
        List.replace_at(all_lines(), 3, sp("Theo", "Right.", "Yes indeed."))

      expect(ClientMock, :chat, fn _, _, _ -> ok(reply(lines)) end)
      assert {:ok, r} = Analysis.analyze(@script, settings: @settings)
      assert [w] = r.warnings
      assert w =~ "Line 4" and w =~ ~s(changes "Right" to "Yes indeed")
    end

    test "gap_ms out of range is clamped" do
      lines = [sp("Mara", "So what should I have done?", nil, nil, 99_999)]
      expect(ClientMock, :chat, fn _, _, _ -> ok(reply(lines)) end)
      assert {:ok, %{lines: [%{gap_ms: 3000}]}} = Analysis.analyze(@script, settings: @settings)
    end
  end

  describe "retry and format fallback" do
    test "invalid JSON, then a retry that feeds the problem back" do
      {:ok, calls} = Agent.start_link(fn -> [] end)

      expect(ClientMock, :chat, 2, fn _, messages, _ ->
        Agent.update(calls, &[messages | &1])

        case length(messages) do
          2 -> ok("Sorry, here is the thing: not json")
          4 -> ok(reply())
        end
      end)

      assert {:ok, r} = Analysis.analyze(@script, settings: @settings)
      assert r.warnings == []
      assert [_, second] = Enum.reverse(Agent.get(calls, & &1))

      assert [_, _, %{role: "assistant", content: "Sorry" <> _}, %{role: "user", content: fb}] =
               second

      assert fb =~ "not contain valid JSON"

      # both requests are kept; only the good one has a parsed result
      assert [%{parsed: nil}, %{parsed: %{"title" => _}}] = r.responses
    end

    test "schema errors are fed back and a corrected reply is accepted" do
      bad = reply([Map.put(sp("Ghost", "Right."), "kind", "speech")])

      expect(ClientMock, :chat, 2, fn _, messages, _ ->
        case messages do
          [_, _] ->
            ok(bad)

          [_, _, _, %{content: fb}] ->
            assert fb =~ ~s(lines[0].character "Ghost" is not listed)
            ok(reply())
        end
      end)

      assert {:ok, %{lines: lines}} = Analysis.analyze(@script, settings: @settings)
      assert length(lines) == 9
    end

    test "still invalid after the single retry is an error" do
      expect(ClientMock, :chat, 2, fn _, _, _ -> ok(~s({"title": "x"})) end)

      assert {:error, {:invalid_response, errors}} =
               Analysis.analyze(@script, settings: @settings)

      assert Enum.any?(errors, &(&1 =~ "\"lines\" is missing"))
    end

    test "json_schema unsupported falls back to json_object, and remembers it" do
      expect(ClientMock, :chat, 2, fn _, _, opts ->
        case opts[:format] do
          :json_schema -> {:error, {:http, 400, "response_format json_schema is not supported"}}
          :json_object -> ok(reply())
        end
      end)

      assert {:ok, r} = Analysis.analyze(@script, settings: @settings)
      assert [%{request: %{format: :json_object}}] = r.responses
    end

    test "falls through to plain text and extracts fenced JSON from prose" do
      expect(ClientMock, :chat, 3, fn _, _, opts ->
        case opts[:format] do
          :json_schema -> {:error, {:http, 422, "nope"}}
          :json_object -> {:error, {:http, 400, "nope"}}
          :text -> ok("Sure! Here is the analysis:\n\n```json\n#{reply()}\n```\n\nLet me know.")
        end
      end)

      assert {:ok, r} = Analysis.analyze(@script, settings: @settings)
      assert r.warnings == []
      assert length(r.lines) == 9
      assert [%{request: %{format: :text}}] = r.responses
    end

    test "other errors are returned, auth failures do not trigger fallback" do
      expect(ClientMock, :chat, fn _, _, _ -> {:error, {:http, 401, "Invalid API key"}} end)
      assert {:error, {:http, 401, _}} = Analysis.analyze(@script, settings: @settings)

      expect(ClientMock, :chat, fn _, _, _ -> {:error, {:transport, :econnrefused}} end)

      assert {:error, {:transport, :econnrefused}} =
               Analysis.analyze(@script, settings: @settings)
    end
  end

  describe "long scripts and truncation" do
    # A fake model that answers from the script text it is shown, like a real one would.
    defp fake_model(parent) do
      fn _, messages, _ ->
        user = messages |> List.last() |> Map.fetch!(:content)
        send(parent, {:prompt, user})

        lines =
          Enum.filter(all_lines(), fn l ->
            needle = if l["kind"] == "cue", do: "[music]", else: l["source_text"]
            String.contains?(user, needle)
          end)

        ok(reply(lines))
      end
    end

    test "a reply cut off by the token limit is re-chunked on speaker turns" do
      parent = self()

      expect(ClientMock, :chat, 3, fn s, messages, opts ->
        user = messages |> List.last() |> Map.fetch!(:content)

        if user =~ "FIRST part" or user =~ "LATER part" do
          fake_model(parent).(s, messages, opts)
        else
          ok(~s({"title": "Choosing Fir), "length")
        end
      end)

      assert {:ok, r} = Analysis.analyze(@script, settings: @settings)

      assert length(r.lines) == 9
      assert r.warnings == []
      assert Enum.map(r.characters, & &1.name) == ["Mara", "Theo"]

      assert_received {:prompt, first}
      assert_received {:prompt, second}
      assert first =~ "FIRST part" and second =~ "LATER part"
      # the character list is carried forward
      assert second =~ "Mara" and second =~ "voice_hint"
      refute second =~ "host a show"
      assert String.contains?(first <> second, "Theo: Ten times magnification")

      # the truncated attempt is kept too
      assert [%{parsed: nil, raw_response: trunc}, %{parsed: %{}}, %{parsed: %{}}] = r.responses
      assert trunc =~ "Choosing Fir"
    end

    test "a truncated reply that cannot be split is an error" do
      expect(ClientMock, :chat, fn _, _, _ -> ok("{", "length") end)
      assert {:error, :truncated} = Analysis.analyze("Just one short line.", settings: @settings)
    end

    test "a script over chunk_chars is split up front, characters carried forward" do
      parent = self()
      stub(ClientMock, :chat, fake_model(parent))

      assert {:ok, r} = Analysis.analyze(@script, settings: @settings, chunk_chars: 150)
      assert length(r.lines) == 9
      assert r.warnings == []
      assert r.title == "Choosing First Binoculars"
      n = length(r.responses)
      assert n >= 3

      prompts =
        for _ <- 1..n,
            do:
              (receive do
                 {:prompt, p} -> p
               end)

      assert [first | later] = prompts
      assert first =~ "FIRST part"
      assert Enum.all?(later, &(&1 =~ "LATER part"))
      assert List.last(later) =~ ~s("name":"Theo")

      # repeated title/summary across chunks are not duplicated
      assert r.summary == "Mara admits she bought a telescope first; Theo recommends binoculars."
    end
  end

  describe "input problems" do
    test "empty script and unconfigured endpoint never call the AI" do
      assert {:error, :empty_script} = Analysis.analyze("  \n ", settings: @settings)

      assert {:error, :ai_not_configured} =
               Analysis.analyze("hi", settings: %Setting{ai_base_url: "x"})
    end

    test "CRLF scripts work" do
      expect(ClientMock, :chat, fn _, _, _ -> ok(reply()) end)
      script = String.replace(@script, "\n", "\r\n")
      assert {:ok, %{warnings: []}} = Analysis.analyze(script, settings: @settings)
    end
  end
end
