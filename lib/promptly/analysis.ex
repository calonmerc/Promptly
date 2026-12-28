defmodule Promptly.Analysis do
  @moduledoc """
  Turns a pasted script into a title, summary, show notes, characters and ordered lines using
  the AI endpoint (`Promptly.AI.Client.impl/0`).

  The model is not trusted. Its reply is validated in code (`Promptly.Analysis.Schema`) and, if
  invalid, retried once with the errors. Then `Promptly.Analysis.Check` verifies every
  `source_text` against the script, clamps pauses, reports uncovered script text and flags
  suspicious wording changes.

  Response formats are tried in order `:json_schema`, `:json_object`, `:text` (JSON is extracted
  from prose or code fences). Long scripts are split on speaker turns (`Promptly.Analysis.Chunker`)
  with the character list carried forward; a reply cut off by the token limit
  (`finish_reason: "length"`) is re-split and asked again.
  """
  alias Promptly.AI.Client
  alias Promptly.Analysis.{Check, Chunker, Json, Prompt, Schema, VoiceDescriptions}
  alias Promptly.Settings
  alias Promptly.Settings.Setting

  # HTTP statuses that mean "this endpoint does not support that response format".
  @unsupported [400, 404, 405, 415, 422, 501]
  @default_chunk_chars 12_000

  @type response :: %{
          model: String.t(),
          request: %{format: atom(), messages: [map()]},
          raw_response: String.t(),
          parsed: map() | nil
        }

  @type result :: %{
          title: String.t(),
          summary: String.t(),
          show_notes: String.t(),
          warnings: [String.t()],
          characters: [map()],
          lines: [map()],
          coverage: [map()],
          responses: [response]
        }

  @doc """
  Analyze `script`.

  Options: `:settings` (a `Promptly.Settings.Setting`, default `Settings.get/0`), `:chunk_chars`
  (default `config :promptly, :analysis_chunk_chars`, else #{@default_chunk_chars}), `:formats`
  (default `[:json_schema, :json_object, :text]`).

  Returns `{:ok, result}` or `{:error, reason}`: `:empty_script`, `:ai_not_configured`,
  `{:invalid_response, [error]}` (still invalid after the retry), `:truncated` (reply cut off and
  the text cannot be split further) or whatever the client returned.

  The result also carries `coverage` (see `Promptly.Analysis.Coverage`): notes for expected
  leftovers and `:missing` entries for dropped text.
  """
  @spec analyze(String.t(), keyword()) :: {:ok, result} | {:error, term()}
  def analyze(script, opts \\ []) when is_binary(script) do
    script = String.replace(script, "\r\n", "\n")
    settings = Keyword.get_lazy(opts, :settings, &Settings.get/0)

    cond do
      String.trim(script) == "" ->
        {:error, :empty_script}

      not Settings.ai_configured?(settings) ->
        {:error, :ai_not_configured}

      true ->
        run(script, settings, opts)
    end
  end

  @doc """
  `analyze/2`, then write a sound-only voice description for every speaking character
  (`Promptly.Analysis.VoiceDescriptions`). The characters of the result carry `:voice_description`
  and `:voice_age`, `:voice_pitch`, `:voice_tone`, `:voice_pace`.

  Option `:locked`: characters (maps with `:name` and the `:voice_*` keys) whose voice must stay
  as it is; used when a script is replaced and a person already edited those characters.

  The voice step never fails the analysis. If it cannot run, the result carries a warning and
  characters without voice descriptions; "Rewrite voice descriptions" on the cast page retries.
  Pairs of speakers that still sound too alike are warnings too.
  """
  @spec analyze_and_describe(String.t(), keyword()) :: {:ok, result} | {:error, term()}
  def analyze_and_describe(script, opts \\ []) do
    with {:ok, result} <- analyze(script, opts) do
      {:ok, add_voices(result, opts)}
    end
  end

  defp add_voices(result, opts) do
    speakers =
      result.lines
      |> Enum.filter(&(&1.kind == :speech))
      |> MapSet.new(& &1.character)

    characters = Enum.filter(result.characters, &MapSet.member?(speakers, &1.name))

    voice_opts =
      Keyword.take(opts, [:settings, :formats]) ++ [locked: Keyword.get(opts, :locked, [])]

    case VoiceDescriptions.describe(
           characters,
           VoiceDescriptions.samples(result.lines),
           voice_opts
         ) do
      {:ok, %{voices: voices, warnings: warnings, responses: responses}} ->
        %{
          result
          | characters:
              Enum.map(result.characters, fn c -> Map.merge(c, Map.get(voices, c.name, %{})) end),
            warnings: result.warnings ++ warnings,
            responses: result.responses ++ responses
        }

      {:error, reason} ->
        warning =
          "Voice descriptions could not be written (#{describe_error(reason)}). " <>
            "Use \"Rewrite voice descriptions\" on the cast page to try again."

        %{result | warnings: result.warnings ++ [warning]}
    end
  end

  defp describe_error({:invalid_response, msgs}),
    do: "the AI returned an invalid response: " <> Enum.join(msgs, "; ")

  defp describe_error(:truncated), do: "the AI's answer was cut off"
  defp describe_error(:ai_not_configured), do: "the AI endpoint is not configured"
  defp describe_error(other), do: inspect(other)

  defp run(script, %Setting{} = settings, opts) do
    max = chunk_chars(opts)
    chunks = Chunker.chunks(script, max)

    state = %{
      settings: settings,
      client: Client.impl(),
      formats: Keyword.get(opts, :formats, [:json_schema, :json_object, :text]),
      responses: [],
      parts: [],
      characters: []
    }

    chunks
    |> Enum.reduce_while({:ok, state}, fn chunk, {:ok, st} ->
      case process(chunk, length(chunks) > 1, st) do
        {:ok, st} -> {:cont, {:ok, st}}
        {:error, reason, _st} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, st} -> {:ok, finish(script, st)}
      {:error, _} = error -> error
    end
  end

  defp chunk_chars(opts) do
    Keyword.get(opts, :chunk_chars) ||
      Application.get_env(:promptly, :analysis_chunk_chars, @default_chunk_chars)
  end

  # -- one chunk ---------------------------------------------------------------

  defp process(text, chunked?, st) do
    messages = [
      %{role: "system", content: Prompt.system()},
      %{role: "user", content: Prompt.user(text, st.characters, chunked?, st.parts == [])}
    ]

    case ask(messages, st, true) do
      {:ok, data, st} ->
        {:ok,
         %{
           st
           | parts: st.parts ++ [data],
             characters: merge_characters(st.characters, data.characters)
         }}

      {:truncated, st} ->
        case Chunker.split(text) do
          {:ok, pieces} ->
            Enum.reduce_while(pieces, {:ok, st}, fn piece, {:ok, st} ->
              case process(piece, true, st) do
                {:ok, st} -> {:cont, {:ok, st}}
                other -> {:halt, other}
              end
            end)

          {:error, :indivisible} ->
            {:error, :truncated, st}
        end

      {:error, reason, st} ->
        {:error, reason, st}
    end
  end

  # Call the model; validate; retry once with the errors.
  defp ask(messages, st, retry?) do
    case chat(messages, st) do
      {:error, reason, st} ->
        {:error, reason, st}

      {:ok, resp, format, st} ->
        st = record(st, format, messages, resp)

        if resp.finish_reason == "length" do
          {:truncated, st}
        else
          known = Enum.map(st.characters, & &1.name)

          case parse(resp.content, known) do
            {:ok, raw, data} ->
              {:ok, data, set_parsed(st, raw)}

            {:error, errors} when retry? ->
              retry = [
                %{role: "assistant", content: resp.content},
                %{role: "user", content: Prompt.retry(errors)}
              ]

              ask(messages ++ retry, st, false)

            {:error, errors} ->
              {:error, {:invalid_response, errors}, st}
          end
        end
    end
  end

  # Tries the current format; steps down when the endpoint rejects it.
  defp chat(messages, %{formats: [format | rest]} = st) do
    opts = [format: format, schema: Schema.json_schema(), schema_name: "podcast_analysis"]

    case st.client.chat(st.settings, messages, opts) do
      {:ok, resp} ->
        {:ok, resp, format, st}

      {:error, {:http, status, _}} when status in @unsupported and rest != [] ->
        chat(messages, %{st | formats: rest})

      {:error, reason} ->
        {:error, reason, st}
    end
  end

  defp parse(content, known) do
    case Json.extract(content) do
      {:ok, data} ->
        case Schema.validate(data, known) do
          {:ok, valid} -> {:ok, data, valid}
          {:error, errors} -> {:error, errors}
        end

      {:error, msg} ->
        {:error, [msg <> ". Reply with a single JSON object only."]}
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

  # -- merge -------------------------------------------------------------------

  defp merge_characters(existing, new) do
    Enum.reduce(new, existing, fn c, acc ->
      if Enum.any?(acc, &(String.downcase(&1.name) == String.downcase(c.name))),
        do: acc,
        else: acc ++ [c]
    end)
  end

  defp finish(script, st) do
    parts = st.parts
    lines = Enum.flat_map(parts, & &1.lines)
    names = Enum.map(st.characters, & &1.name)
    checked = Check.run(script, lines, names)

    title = parts |> Enum.map(& &1.title) |> Enum.find("", &(&1 != ""))

    warnings =
      if title == "", do: ["The AI did not give a title."], else: []

    %{
      title: title,
      summary: join(parts, :summary, " "),
      show_notes: join(parts, :show_notes, "\n\n"),
      characters: st.characters,
      lines:
        Enum.map(
          checked.lines,
          &Map.take(&1, [:kind, :character, :source_text, :spoken_text, :delivery, :gap_ms])
        ),
      warnings: warnings ++ checked.warnings,
      coverage: checked.coverage,
      responses: Enum.reverse(st.responses)
    }
  end

  defp join(parts, key, sep) do
    parts
    |> Enum.map(&Map.fetch!(&1, key))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.join(sep)
  end
end
