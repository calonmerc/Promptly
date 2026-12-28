defmodule Promptly.Analysis.Schema do
  @moduledoc """
  The JSON schema sent as `response_format`, and the code-side validation of the reply.

  The model is not trusted: `validate/2` checks the structure and normalizes it to atom keys,
  returning a list of human-readable errors that are fed back to the model on retry.
  """

  @min_gap -600
  @max_gap 3000
  @default_gap 300

  def min_gap, do: @min_gap
  def max_gap, do: @max_gap

  @doc "JSON schema (strict-mode compatible: every property required, no extra properties)."
  def json_schema do
    str = %{"type" => "string"}
    nullable_str = %{"type" => ["string", "null"]}

    character = %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["name", "description", "personality", "voice_hint"],
      "properties" => %{
        "name" => str,
        "description" => str,
        "personality" => str,
        "voice_hint" => str
      }
    }

    line = %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["kind", "character", "source_text", "spoken_text", "delivery", "gap_ms"],
      "properties" => %{
        "kind" => %{"type" => "string", "enum" => ["speech", "cue"]},
        "character" => nullable_str,
        "source_text" => str,
        "spoken_text" => nullable_str,
        "delivery" => nullable_str,
        "gap_ms" => %{"type" => "integer"}
      }
    }

    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["title", "summary", "show_notes", "characters", "lines"],
      "properties" => %{
        "title" => str,
        "summary" => str,
        "show_notes" => str,
        "characters" => %{"type" => "array", "items" => character},
        "lines" => %{"type" => "array", "items" => line}
      }
    }
  end

  @type character :: %{
          name: String.t(),
          description: String.t(),
          personality: String.t(),
          voice_hint: String.t()
        }
  @type line :: %{
          kind: String.t(),
          character: String.t() | nil,
          source_text: String.t(),
          spoken_text: String.t() | nil,
          delivery: String.t() | nil,
          gap_ms: integer()
        }

  @doc """
  Validate decoded JSON. `known_names` are character names from earlier chunks that lines may
  refer to. Returns `{:ok, %{title:, summary:, show_notes:, characters:, lines:}}` (atom keys,
  `kind` is `:speech`/`:cue`) or `{:error, [message]}`.
  """
  @spec validate(term(), [String.t()]) :: {:ok, map()} | {:error, [String.t()]}
  def validate(data, known_names \\ [])

  def validate(data, known_names) when is_map(data) do
    {title, e1} = string_field(data, "title")
    {summary, e2} = string_field(data, "summary")
    {notes, e3} = string_field(data, "show_notes")
    {chars, e4} = characters(data["characters"])
    names = Enum.map(chars, & &1.name) ++ known_names
    {lines, e5} = lines(data["lines"], names)

    case e1 ++ e2 ++ e3 ++ e4 ++ e5 do
      [] ->
        {:ok,
         %{title: title, summary: summary, show_notes: notes, characters: chars, lines: lines}}

      errors ->
        {:error, Enum.take(errors, 20)}
    end
  end

  def validate(_data, _known), do: {:error, ["the top level must be a JSON object"]}

  defp string_field(data, key) do
    case data[key] do
      v when is_binary(v) -> {String.trim(v), []}
      nil -> {"", ["\"#{key}\" is missing"]}
      _ -> {"", ["\"#{key}\" must be a string"]}
    end
  end

  defp characters(list) when is_list(list) do
    {chars, errors} =
      list
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn
        {%{} = c, i}, {chars, errs} ->
          name = trim(c["name"])

          if name == "" do
            {chars, ["characters[#{i}] has no name" | errs]}
          else
            ch = %{
              name: name,
              description: trim(c["description"]),
              personality: trim(c["personality"]),
              voice_hint: trim(c["voice_hint"])
            }

            {[ch | chars], errs}
          end

        {_, i}, {chars, errs} ->
          {chars, ["characters[#{i}] must be an object" | errs]}
      end)

    {chars |> Enum.reverse() |> dedupe(), Enum.reverse(errors)}
  end

  defp characters(nil), do: {[], ["\"characters\" is missing"]}
  defp characters(_), do: {[], ["\"characters\" must be an array"]}

  defp dedupe(chars), do: Enum.uniq_by(chars, &String.downcase(&1.name))

  defp lines(list, names) when is_list(list) do
    if list == [] do
      {[], ["\"lines\" is empty"]}
    else
      canon = Map.new(names, fn n -> {String.downcase(n), n} end)

      {lines, errors} =
        list
        |> Enum.with_index()
        |> Enum.reduce({[], []}, fn {l, i}, {lines, errs} ->
          case line(l, i, canon) do
            {:ok, line} -> {[line | lines], errs}
            {:error, e} -> {lines, Enum.reverse(e) ++ errs}
          end
        end)

      {Enum.reverse(lines), Enum.reverse(errors)}
    end
  end

  defp lines(nil, _), do: {[], ["\"lines\" is missing"]}
  defp lines(_, _), do: {[], ["\"lines\" must be an array"]}

  defp line(%{} = l, i, canon) do
    p = "lines[#{i}]"
    kind = l["kind"]
    source = trim(l["source_text"])

    {gap, gap_errors} = gap(l["gap_ms"], p)
    delivery = l["delivery"] |> trim() |> nilify()

    common =
      cond do
        kind not in ["speech", "cue"] -> ["#{p}.kind must be \"speech\" or \"cue\""]
        source == "" -> ["#{p}.source_text is empty"]
        true -> []
      end

    case {kind, common ++ gap_errors} do
      {"speech", []} ->
        spoken = trim(l["spoken_text"])
        character = trim(l["character"])

        errors =
          if(spoken == "",
            do: ["#{p}.spoken_text is empty (copy source_text if nothing changes)"],
            else: []
          ) ++
            character_errors(character, canon, p)

        if errors == [] do
          {:ok,
           %{
             kind: :speech,
             character: Map.fetch!(canon, String.downcase(character)),
             source_text: source,
             spoken_text: spoken,
             delivery: delivery,
             gap_ms: gap
           }}
        else
          {:error, errors}
        end

      {"cue", []} ->
        {:ok,
         %{
           kind: :cue,
           character: nil,
           source_text: source,
           spoken_text: nil,
           delivery: delivery,
           gap_ms: gap
         }}

      {_, errors} ->
        {:error, errors}
    end
  end

  defp line(_, i, _), do: {:error, ["lines[#{i}] must be an object"]}

  defp character_errors("", _canon, p), do: ["#{p}.character is missing for a speech line"]

  defp character_errors(character, canon, p) do
    if Map.has_key?(canon, String.downcase(character)),
      do: [],
      else: ["#{p}.character #{inspect(character)} is not listed in \"characters\""]
  end

  defp gap(nil, _p), do: {@default_gap, []}
  defp gap(n, _p) when is_integer(n), do: {n, []}
  defp gap(n, _p) when is_float(n), do: {round(n), []}

  defp gap(s, p) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, ""} -> {n, []}
      _ -> {@default_gap, ["#{p}.gap_ms must be an integer"]}
    end
  end

  defp gap(_, p), do: {@default_gap, ["#{p}.gap_ms must be an integer"]}

  defp trim(v) when is_binary(v), do: String.trim(v)
  defp trim(_), do: ""

  defp nilify(""), do: nil
  defp nilify(s), do: s
end
