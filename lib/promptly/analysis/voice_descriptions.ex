defmodule Promptly.Analysis.VoiceDescriptions do
  @moduledoc """
  Writes a sound-only voice description for every speaking character, all in one request so the
  model sees the whole cast.

  Besides a free-text description each character gets four traits from fixed lists (age, pitch,
  tone, pace). The model is not trusted to keep speakers apart: in code, every pair of speakers
  must differ on at least three of the four traits (any different value counts). If a pair does
  not, the problems go back to the model once. Pairs that are still too alike after that are
  reported as warnings, so the problem shows up before any audio is generated.

  Characters a person has edited can be passed as `:locked`. Their traits are given to the model
  as fixed and are never changed.

  Everything here is pure except `describe/3`, which calls the AI endpoint.
  """
  alias Promptly.AI.Client
  alias Promptly.Settings

  @traits [
    age: ["child", "young adult", "adult", "middle-aged", "older"],
    pitch: ["very low", "low", "medium", "high", "very high"],
    tone: ["warm", "dry", "bright", "smooth", "gravelly", "breathy"],
    pace: ["very slow", "slow", "medium", "fast", "very fast"]
  ]

  @min_differences 3
  @max_description 500
  @sample_lines 3
  @sample_chars 240
  # HTTP statuses that mean "this endpoint does not support that response format".
  @unsupported [400, 404, 405, 415, 422, 501]

  @system """
  You write voice descriptions for the speakers of a podcast script, for a text-to-speech production. Only what the voice SOUNDS like matters.

  Reply with ONE JSON object and nothing else: no prose, no code fences:

  {"voices": [ {"character": string, "age": string, "pitch": string, "tone": string, "pace": string, "description": string} ]}

  Rules:
  - Write one entry for every character in the input, using the name exactly as given.
  - "age", "pitch", "tone" and "pace" must each be exactly one of the allowed values listed in the input.
  - "description" is one or two sentences describing the SOUND of the voice only: the age it suggests, pitch, tone, pace, texture, energy, accent if the script implies one. Do NOT describe appearance, job, role, personality, backstory or what the character says. Do not use the character's name.
  - The voices must be easy to tell apart by ear. Any two characters must differ on AT LEAST #{@min_differences} of the four traits (age, pitch, tone, pace). Plan all the voices together before writing them, and spread them across the allowed values. Do not give two characters the same pitch and pace.
  - A character with a "fixed" entry already has a voice. Copy its values exactly and make every other voice differ from it on at least #{@min_differences} traits.
  """

  def traits, do: @traits
  def trait_names, do: Keyword.keys(@traits)
  def min_differences, do: @min_differences
  def max_description, do: @max_description

  @doc "The `characters` field that stores a trait: `field(:age)` is `:voice_age`."
  def field(trait), do: :"voice_#{trait}"

  # -- pure checks ---------------------------------------------------------------

  @doc """
  Pairs of characters that sound too alike. `characters` are maps or structs with `:name` and
  `:voice_age`, `:voice_pitch`, `:voice_tone`, `:voice_pace`. Characters missing a trait are
  skipped (they cannot be compared). Each result is
  `%{a: name, b: name, differing: [trait]}` with fewer than three differing traits.
  """
  @spec conflicts([map()]) :: [%{a: String.t(), b: String.t(), differing: [atom()]}]
  def conflicts(characters) do
    comparable = Enum.filter(characters, &complete?/1)

    for {a, i} <- Enum.with_index(comparable),
        b <- Enum.drop(comparable, i + 1),
        differing = differing(a, b),
        length(differing) < @min_differences do
      %{a: a.name, b: b.name, differing: differing}
    end
  end

  @doc "Traits on which two characters have different values."
  def differing(a, b) do
    for trait <- trait_names(), Map.get(a, field(trait)) != Map.get(b, field(trait)), do: trait
  end

  @doc "True when all four traits are set."
  def complete?(character), do: Enum.all?(trait_names(), &present?(Map.get(character, field(&1))))

  @doc "A readable sentence for one `conflicts/1` entry."
  def describe_conflict(%{a: a, b: b, differing: differing}) do
    same = trait_names() -- differing

    "#{a} and #{b} sound too alike: they differ on #{length(differing)} of #{length(trait_names())} " <>
      "traits (#{list(differing)}) and share #{list(same)}. Any two voices should differ on at least " <>
      "#{@min_differences}."
  end

  defp list([]), do: "nothing"
  defp list(items), do: Enum.join(items, ", ")

  defp present?(v), do: is_binary(v) and String.trim(v) != ""

  @doc """
  Sample lines per speaking character, in script order: `%{name => [text]}` (first few lines).
  Accepts analysis lines (`kind: :speech`, `character: name`) and `Line` structs (`kind: "speech"`,
  `character: %{name: _}`).
  """
  @spec samples([map()]) :: %{String.t() => [String.t()]}
  def samples(lines) do
    Enum.reduce(lines, %{}, fn line, acc ->
      with true <- line.kind in [:speech, "speech"],
           name when is_binary(name) <- character_name(line.character) do
        text = line.spoken_text || line.source_text || ""
        Map.update(acc, name, [text], &(&1 ++ [text]))
      else
        _ -> acc
      end
    end)
    |> Map.new(fn {name, texts} ->
      {name, texts |> Enum.reject(&(&1 == "")) |> Enum.take(@sample_lines)}
    end)
  end

  defp character_name(nil), do: nil
  defp character_name(name) when is_binary(name), do: name
  defp character_name(%{name: name}), do: name
  defp character_name(_), do: nil

  # -- validation ----------------------------------------------------------------

  @doc "The JSON schema sent as `response_format` (strict-mode compatible)."
  def json_schema do
    str = %{"type" => "string"}

    voice_props =
      Map.new(@traits, fn {trait, values} ->
        {Atom.to_string(trait), %{"type" => "string", "enum" => values}}
      end)
      |> Map.merge(%{"character" => str, "description" => str})

    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["voices"],
      "properties" => %{
        "voices" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "additionalProperties" => false,
            "required" => ["character", "age", "pitch", "tone", "pace", "description"],
            "properties" => voice_props
          }
        }
      }
    }
  end

  @doc """
  Validate the decoded reply for `characters` (maps with `:name`). `locked` maps character names
  (any case) to their fixed values (`:voice_*` keys); those win over whatever the model wrote.

  Returns `{:ok, %{name => %{voice_description:, voice_age:, ...}}}` keyed by the character's
  own name, or `{:error, [message]}`.
  """
  @spec validate(term(), [map()], map()) :: {:ok, map()} | {:error, [String.t()]}
  def validate(data, characters, locked \\ %{})

  def validate(%{"voices" => voices}, characters, locked) when is_list(voices) do
    names = Map.new(characters, &{String.downcase(&1.name), &1.name})

    {found, errors} =
      voices
      |> Enum.with_index()
      |> Enum.reduce({%{}, []}, fn {v, i}, {found, errs} ->
        case voice(v, i, names, locked) do
          {:ok, name, value} -> {Map.put_new(found, name, value), errs}
          {:error, e} -> {found, errs ++ e}
        end
      end)

    # An entry that exists but is invalid is reported once, not also as missing.
    seen =
      for %{} = v <- voices,
          name =
            Map.get(
              names,
              v |> Map.get("character") |> to_string() |> String.trim() |> String.downcase()
            ),
          into: MapSet.new(),
          do: name

    missing = for c <- characters, not MapSet.member?(seen, c.name), do: c.name

    errors =
      errors ++
        Enum.map(missing, &"There is no entry for #{inspect(&1)}. Write one for every character.")

    if errors == [], do: {:ok, found}, else: {:error, Enum.take(errors, 20)}
  end

  def validate(_data, _characters, _locked),
    do: {:error, ["the top level must be an object with a \"voices\" array"]}

  defp voice(%{} = v, i, names, locked) do
    p = "voices[#{i}]"

    case Map.fetch(
           names,
           v |> Map.get("character") |> to_string() |> String.trim() |> String.downcase()
         ) do
      :error ->
        {:error, ["#{p}.character #{inspect(v["character"])} is not one of the characters"]}

      {:ok, name} ->
        fixed = Map.get(locked, String.downcase(name))
        if fixed, do: {:ok, name, locked_voice(fixed, v)}, else: free_voice(v, p, name)
    end
  end

  defp voice(_, i, _names, _locked), do: {:error, ["voices[#{i}] must be an object"]}

  defp locked_voice(fixed, v) do
    description = fixed |> Map.get(:voice_description) |> to_string() |> String.trim()

    description =
      if description == "",
        do: v |> Map.get("description") |> to_string() |> String.trim(),
        else: description

    Map.new(trait_names(), &{field(&1), Map.fetch!(fixed, field(&1))})
    |> Map.put(:voice_description, String.slice(description, 0, @max_description))
  end

  defp free_voice(v, p, name) do
    {traits, errors} =
      Enum.reduce(@traits, {%{}, []}, fn {trait, allowed}, {acc, errs} ->
        value =
          v |> Map.get(Atom.to_string(trait)) |> to_string() |> String.trim() |> String.downcase()

        if value in allowed,
          do: {Map.put(acc, field(trait), value), errs},
          else:
            {acc,
             errs ++
               ["#{p}.#{trait} #{inspect(value)} must be one of: #{Enum.join(allowed, ", ")}"]}
      end)

    description = v |> Map.get("description") |> to_string() |> String.trim()

    errors =
      cond do
        description == "" ->
          errors ++ ["#{p}.description is empty"]

        String.length(description) > @max_description ->
          errors ++ ["#{p}.description is longer than #{@max_description} characters"]

        true ->
          errors
      end

    if errors == [],
      do: {:ok, name, Map.put(traits, :voice_description, description)},
      else: {:error, errors}
  end

  # -- the request ---------------------------------------------------------------

  @doc "The user message: every speaking character with a few sample lines and any fixed voice."
  def user_message(characters, samples, locked \\ %{}) do
    entries =
      Enum.map(characters, fn c ->
        fixed =
          case Map.get(locked, String.downcase(c.name)) do
            nil ->
              nil

            f ->
              Map.new(trait_names(), &{Atom.to_string(&1), Map.get(f, field(&1))})
              |> Map.put("description", Map.get(f, :voice_description))
          end

        %{
          name: c.name,
          description: Map.get(c, :description) || "",
          personality: Map.get(c, :personality) || "",
          sample_lines:
            samples |> Map.get(c.name, []) |> Enum.map(&String.slice(&1, 0, @sample_chars)),
          fixed: fixed
        }
      end)

    allowed = Map.new(@traits, fn {t, v} -> {Atom.to_string(t), v} end)

    "Allowed values:\n" <>
      Jason.encode!(allowed) <> "\n\nCharacters:\n" <> Jason.encode!(entries)
  end

  @doc "Feedback for the single retry."
  def retry_message(errors) do
    "Your reply had these problems:\n" <>
      Enum.map_join(errors, "\n", &("- " <> &1)) <>
      "\n\nReturn the complete corrected JSON object only, following the rules in the first message."
  end

  # -- the call ------------------------------------------------------------------

  @type response :: %{
          model: String.t(),
          request: %{format: atom(), messages: [map()]},
          raw_response: String.t(),
          parsed: map() | nil
        }

  @doc """
  Ask the model for voice descriptions.

  `characters` are the speaking characters (`:name`, `:description`, `:personality`). `samples`
  is `samples/1`. Options: `:locked` (maps with `:name` and `:voice_*` fixed values, only used when
  all four traits are set), `:settings`, `:formats` (default `[:json_schema, :json_object, :text]`).

  Returns `{:ok, %{voices: %{name => map}, warnings: [String.t()], responses: [response]}}`.
  Voices are keyed by character name and use the `characters` field names. With no characters the
  result is empty and the AI is not called. Errors: `:ai_not_configured`, `:truncated`,
  `{:invalid_response, [msg]}` (still wrong after the retry) or whatever the client returned.
  """
  @spec describe([map()], map(), keyword()) :: {:ok, map()} | {:error, term()}
  def describe(characters, samples, opts \\ [])

  def describe([], _samples, _opts), do: {:ok, %{voices: %{}, warnings: [], responses: []}}

  def describe(characters, samples, opts) do
    settings = Keyword.get_lazy(opts, :settings, &Settings.get/0)

    if Settings.ai_configured?(settings) do
      locked = locked_map(Keyword.get(opts, :locked, []), characters)

      st = %{
        settings: settings,
        client: Client.impl(),
        formats: Keyword.get(opts, :formats, [:json_schema, :json_object, :text]),
        responses: [],
        characters: characters,
        locked: locked
      }

      messages = [
        %{role: "system", content: String.trim(@system)},
        %{role: "user", content: user_message(characters, samples, locked)}
      ]

      case ask(messages, st, true, nil) do
        {:ok, voices, st} ->
          {:ok,
           %{
             voices: voices,
             warnings: warnings(characters, voices),
             responses: Enum.reverse(st.responses)
           }}

        {:error, reason, _st} ->
          {:error, reason}
      end
    else
      {:error, :ai_not_configured}
    end
  end

  # Only characters with all four traits count as fixed.
  defp locked_map(locked, characters) do
    names = MapSet.new(characters, &String.downcase(&1.name))

    for l <- locked, complete?(l), MapSet.member?(names, String.downcase(l.name)), into: %{} do
      {String.downcase(l.name), l}
    end
  end

  # `fallback` is a valid reply that still had too-alike pairs; it is used if the retry fails.
  defp ask(messages, st, retry?, fallback) do
    case chat(messages, st) do
      {:error, reason, st} ->
        if fallback, do: {:ok, fallback, st}, else: {:error, reason, st}

      {:ok, resp, format, st} ->
        st = record(st, format, messages, resp)

        if resp.finish_reason == "length" do
          if fallback, do: {:ok, fallback, st}, else: {:error, :truncated, st}
        else
          evaluate(resp, messages, st, retry?, fallback)
        end
    end
  end

  defp evaluate(resp, messages, st, retry?, fallback) do
    case parse(resp.content, st) do
      {:ok, voices, blocking, data} ->
        st = set_parsed(st, data)

        cond do
          blocking == [] ->
            {:ok, voices, st}

          retry? ->
            retry(resp, messages, st, Enum.map(blocking, &describe_conflict/1), voices)

          true ->
            {:ok, voices, st}
        end

      {:error, errors} when retry? ->
        retry(resp, messages, st, errors, fallback)

      {:error, errors} ->
        if fallback, do: {:ok, fallback, st}, else: {:error, {:invalid_response, errors}, st}
    end
  end

  defp retry(resp, messages, st, errors, fallback) do
    follow_up = [
      %{role: "assistant", content: resp.content},
      %{role: "user", content: retry_message(errors)}
    ]

    ask(messages ++ follow_up, st, false, fallback)
  end

  # `blocking` are the pairs the model can still fix (at least one is not locked).
  defp parse(content, st) do
    case Promptly.Analysis.Json.extract(content) do
      {:ok, data} ->
        with {:ok, voices} <- validate(data, st.characters, st.locked) do
          {:ok, voices, blocking_conflicts(st.characters, voices, st.locked), data}
        end

      {:error, msg} ->
        {:error, [msg <> ". Reply with a single JSON object only."]}
    end
  end

  defp blocking_conflicts(characters, voices, locked) do
    characters
    |> with_voices(voices)
    |> conflicts()
    |> Enum.reject(fn %{a: a, b: b} ->
      Map.has_key?(locked, String.downcase(a)) and Map.has_key?(locked, String.downcase(b))
    end)
  end

  defp warnings(characters, voices) do
    characters
    |> with_voices(voices)
    |> conflicts()
    |> Enum.map(&("Voice descriptions: " <> describe_conflict(&1)))
  end

  defp with_voices(characters, voices),
    do: Enum.map(characters, &Map.merge(%{name: &1.name}, Map.fetch!(voices, &1.name)))

  # Tries the current format; steps down when the endpoint rejects it.
  defp chat(messages, %{formats: [format | rest]} = st) do
    opts = [format: format, schema: json_schema(), schema_name: "voice_descriptions"]

    case st.client.chat(st.settings, messages, opts) do
      {:ok, resp} ->
        {:ok, resp, format, st}

      {:error, {:http, status, _}} when status in @unsupported and rest != [] ->
        chat(messages, %{st | formats: rest})

      {:error, reason} ->
        {:error, reason, st}
    end
  end

  defp record(st, format, messages, resp) do
    entry = %{
      model: st.settings.ai_model,
      request: %{format: format, messages: messages},
      raw_response: resp.raw,
      parsed: nil
    }

    %{st | responses: [entry | st.responses]}
  end

  defp set_parsed(%{responses: [head | tail]} = st, parsed),
    do: %{st | responses: [%{head | parsed: parsed} | tail]}
end
