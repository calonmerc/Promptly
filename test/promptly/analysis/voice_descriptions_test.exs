defmodule Promptly.Analysis.VoiceDescriptionsTest do
  use ExUnit.Case, async: true

  import Mox

  alias Promptly.Analysis.VoiceDescriptions, as: VD
  alias Promptly.AI.ClientMock
  alias Promptly.Settings.Setting

  setup :set_mox_from_context
  setup :verify_on_exit!

  @settings %Setting{ai_base_url: "http://ai.test/v1", ai_api_key: "k", ai_model: "test-model"}

  @mara %{name: "Mara", description: "Co-host", personality: "curious"}
  @theo %{name: "Theo", description: "Expert", personality: "dry"}
  @ivy %{name: "Ivy", description: "Guest", personality: "shy"}

  defp voice(name, age, pitch, tone, pace, desc \\ "A voice.") do
    %{
      "character" => name,
      "age" => age,
      "pitch" => pitch,
      "tone" => tone,
      "pace" => pace,
      "description" => desc
    }
  end

  defp reply(voices), do: Jason.encode!(%{"voices" => voices})

  defp ok(content), do: {:ok, %{content: content, raw: content, finish_reason: "stop"}}

  # Four traits that all differ from `quiet/0`.
  defp bright(name), do: voice(name, "young adult", "high", "bright", "fast", "Bright and quick.")
  defp deep(name), do: voice(name, "older", "low", "gravelly", "slow", "Deep and slow.")

  defp char(name, age, pitch, tone, pace),
    do: %{name: name, voice_age: age, voice_pitch: pitch, voice_tone: tone, voice_pace: pace}

  describe "conflicts/1" do
    test "pairs must differ on at least three of the four traits" do
      a = char("A", "adult", "low", "warm", "slow")
      same_two = char("B", "adult", "low", "dry", "fast")
      exactly_three = char("C", "older", "high", "warm", "fast")
      all_four = char("D", "child", "very high", "bright", "very fast")

      assert [%{a: "A", b: "B", differing: [:tone, :pace]}] = VD.conflicts([a, same_two])
      assert VD.conflicts([a, exactly_three]) == []
      assert VD.conflicts([a, all_four]) == []
    end

    test "any different value counts, neighbours included" do
      a = char("A", "adult", "low", "warm", "slow")
      b = char("B", "middle-aged", "very low", "dry", "slow")

      assert VD.conflicts([a, b]) == []
    end

    test "every pair is checked and characters without traits are skipped" do
      a = char("A", "adult", "low", "warm", "slow")
      b = char("B", "adult", "low", "warm", "slow")
      c = char("C", "adult", "low", "warm", "slow")
      none = %{name: "N", voice_age: nil, voice_pitch: nil, voice_tone: nil, voice_pace: nil}

      pairs = [a, b, c, none] |> VD.conflicts() |> Enum.map(&{&1.a, &1.b})
      assert pairs == [{"A", "B"}, {"A", "C"}, {"B", "C"}]
    end

    test "the message names the pair and the shared traits" do
      [conflict] =
        VD.conflicts([
          char("Mara", "adult", "low", "warm", "slow"),
          char("Theo", "adult", "low", "dry", "fast")
        ])

      message = VD.describe_conflict(conflict)
      assert message =~ "Mara and Theo"
      assert message =~ "2 of 4"
      assert message =~ "share age, pitch"
    end
  end

  describe "validate/3" do
    test "accepts a full reply and keys it by the character's own name" do
      data = %{"voices" => [bright("mara"), deep("THEO")]}
      assert {:ok, voices} = VD.validate(data, [@mara, @theo])

      assert %{
               voice_age: "young adult",
               voice_pitch: "high",
               voice_tone: "bright",
               voice_pace: "fast",
               voice_description: "Bright and quick."
             } = voices["Mara"]

      assert voices["Theo"].voice_pitch == "low"
    end

    test "rejects values outside the lists, missing characters and empty descriptions" do
      data = %{
        "voices" => [
          voice("Mara", "young", "high", "bright", "fast"),
          voice("Ghost", "adult", "low", "warm", "slow")
        ]
      }

      assert {:error, errors} = VD.validate(data, [@mara, @theo])
      assert Enum.any?(errors, &(&1 =~ "voices[0].age" and &1 =~ "young adult"))
      assert Enum.any?(errors, &(&1 =~ "\"Ghost\" is not one of the characters"))
      assert Enum.any?(errors, &(&1 =~ ~s(no entry for "Theo")))

      assert {:error, [e]} =
               VD.validate(%{"voices" => [voice("Mara", "adult", "low", "warm", "slow", " ")]}, [
                 @mara
               ])

      assert e =~ "description is empty"
    end

    test "a locked character keeps its own values whatever the model wrote" do
      locked = %{
        "mara" => %{
          name: "Mara",
          voice_description: "Mine.",
          voice_age: "child",
          voice_pitch: "very high",
          voice_tone: "breathy",
          voice_pace: "very fast"
        }
      }

      data = %{"voices" => [deep("Mara"), bright("Theo")]}
      assert {:ok, voices} = VD.validate(data, [@mara, @theo], locked)
      assert %{voice_age: "child", voice_description: "Mine."} = voices["Mara"]
      assert voices["Theo"].voice_age == "young adult"
    end

    test "a non-object reply is an error" do
      assert {:error, [_]} = VD.validate(%{"nope" => 1}, [@mara])
    end
  end

  describe "samples/1" do
    test "takes the first spoken lines per character from analysis lines and structs" do
      lines = [
        %{kind: :speech, character: "Mara", source_text: "a", spoken_text: "A one."},
        %{kind: :cue, character: nil, source_text: "music", spoken_text: nil},
        %{kind: "speech", character: %{name: "Theo"}, source_text: "b", spoken_text: nil},
        %{kind: :speech, character: "Mara", source_text: "c", spoken_text: "C."},
        %{kind: :speech, character: "Mara", source_text: "d", spoken_text: "D."},
        %{kind: :speech, character: "Mara", source_text: "e", spoken_text: "E."}
      ]

      assert %{"Mara" => ["A one.", "C.", "D."], "Theo" => ["b"]} == VD.samples(lines)
    end
  end

  describe "describe/3" do
    test "writes all voices in one request and returns no warnings when they differ" do
      expect(ClientMock, :chat, fn _s, messages, opts ->
        assert opts[:schema_name] == "voice_descriptions"
        assert [%{role: "system"}, %{role: "user", content: user}] = messages
        assert user =~ "Mara" and user =~ "Theo" and user =~ "I bought the telescope first."
        ok(reply([bright("Mara"), deep("Theo")]))
      end)

      samples = %{"Mara" => ["I bought the telescope first."], "Theo" => ["Right."]}

      assert {:ok, %{voices: voices, warnings: [], responses: [response]}} =
               VD.describe([@mara, @theo], samples, settings: @settings)

      assert voices["Mara"].voice_tone == "bright"
      assert voices["Theo"].voice_description == "Deep and slow."
      assert response.model == "test-model"
      assert is_map(response.parsed)
    end

    test "the request is the strict JSON schema with the allowed values" do
      expect(ClientMock, :chat, fn _s, _m, opts ->
        item = opts[:schema]["properties"]["voices"]["items"]
        assert item["properties"]["pitch"]["enum"] == VD.traits()[:pitch]
        assert item["required"] == ~w(character age pitch tone pace description)
        ok(reply([bright("Mara")]))
      end)

      assert {:ok, _} = VD.describe([@mara], %{}, settings: @settings)
    end

    test "sends the problems back once when two voices are too alike" do
      parent = self()

      expect(ClientMock, :chat, 2, fn _s, messages, _o ->
        send(parent, {:messages, messages})

        case length(messages) do
          2 -> ok(reply([deep("Mara"), voice("Theo", "older", "low", "warm", "fast")]))
          4 -> ok(reply([deep("Mara"), bright("Theo")]))
        end
      end)

      assert {:ok, %{voices: voices, warnings: [], responses: [first, second]}} =
               VD.describe([@mara, @theo], %{}, settings: @settings)

      assert voices["Theo"].voice_tone == "bright"
      assert first.parsed != nil and second.parsed != nil

      assert_received {:messages, _}
      assert_received {:messages, retry}
      assert [_, _, %{role: "assistant"}, %{role: "user", content: feedback}] = retry
      assert feedback =~ "Mara and Theo sound too alike"
      assert feedback =~ "differ on 2 of 4"
    end

    test "pairs still alike after the retry become warnings, and the result is kept" do
      alike = reply([deep("Mara"), voice("Theo", "older", "low", "warm", "fast")])
      expect(ClientMock, :chat, 2, fn _, _, _ -> ok(alike) end)

      assert {:ok, %{voices: voices, warnings: [warning]}} =
               VD.describe([@mara, @theo], %{}, settings: @settings)

      assert warning =~ "Voice descriptions: Mara and Theo sound too alike"
      assert Map.keys(voices) == ["Mara", "Theo"]
    end

    test "checks every pair of a bigger cast" do
      three = [deep("Mara"), bright("Theo"), voice("Ivy", "older", "low", "dry", "slow")]
      expect(ClientMock, :chat, 2, fn _, _, _ -> ok(reply(three)) end)

      assert {:ok, %{warnings: warnings}} =
               VD.describe([@mara, @theo, @ivy], %{}, settings: @settings)

      assert [only] = warnings
      assert only =~ "Mara and Ivy"
    end

    test "a bad retry falls back to the first valid reply" do
      first = reply([deep("Mara"), voice("Theo", "older", "low", "warm", "fast")])

      expect(ClientMock, :chat, 2, fn _, messages, _ ->
        if length(messages) == 2, do: ok(first), else: ok("not json at all")
      end)

      assert {:ok, %{warnings: [_]}} = VD.describe([@mara, @theo], %{}, settings: @settings)
    end

    test "an invalid reply is retried once, then reported" do
      expect(ClientMock, :chat, 2, fn _, _, _ ->
        ok(reply([voice("Mara", "x", "x", "x", "x")]))
      end)

      assert {:error, {:invalid_response, errors}} =
               VD.describe([@mara], %{}, settings: @settings)

      assert Enum.any?(errors, &(&1 =~ "voices[0].age"))
    end

    test "locked characters are sent as fixed and never changed" do
      locked = [
        %{
          name: "Mara",
          voice_description: "Mine.",
          voice_age: "older",
          voice_pitch: "low",
          voice_tone: "gravelly",
          voice_pace: "slow"
        }
      ]

      expect(ClientMock, :chat, fn _s, [_, %{content: user}], _o ->
        assert user =~ ~s("fixed":{"age":"older")
        assert user =~ ~s("description":"Mine.")
        ok(reply([bright("Mara"), bright("Theo")]))
      end)

      assert {:ok, %{voices: voices, warnings: []}} =
               VD.describe([@mara, @theo], %{}, settings: @settings, locked: locked)

      assert %{voice_age: "older", voice_description: "Mine."} = voices["Mara"]
    end

    test "two locked characters that sound alike are only a warning" do
      same = fn name ->
        %{
          name: name,
          voice_description: "x",
          voice_age: "adult",
          voice_pitch: "low",
          voice_tone: "warm",
          voice_pace: "slow"
        }
      end

      expect(ClientMock, :chat, 1, fn _, _, _ -> ok(reply([bright("Mara"), bright("Theo")])) end)

      assert {:ok, %{warnings: [warning]}} =
               VD.describe([@mara, @theo], %{},
                 settings: @settings,
                 locked: [same.("Mara"), same.("Theo")]
               )

      assert warning =~ "Mara and Theo"
    end

    test "falls back to the next response format when the endpoint rejects one" do
      expect(ClientMock, :chat, fn _, _, opts ->
        assert opts[:format] == :json_schema
        {:error, {:http, 400, "no json_schema"}}
      end)

      expect(ClientMock, :chat, fn _, _, opts ->
        assert opts[:format] == :json_object
        ok(reply([bright("Mara")]))
      end)

      assert {:ok, %{voices: %{"Mara" => _}}} = VD.describe([@mara], %{}, settings: @settings)
    end

    test "a truncated reply is an error" do
      expect(ClientMock, :chat, fn _, _, _ ->
        {:ok, %{content: "{", raw: "{", finish_reason: "length"}}
      end)

      assert {:error, :truncated} = VD.describe([@mara], %{}, settings: @settings)
    end

    test "no characters means no request, and an unconfigured endpoint is an error" do
      assert {:ok, %{voices: voices, warnings: [], responses: []}} =
               VD.describe([], %{}, settings: @settings)

      assert voices == %{}
      assert {:error, :ai_not_configured} = VD.describe([@mara], %{}, settings: %Setting{})
    end
  end
end
