defmodule Promptly.Analysis.Check do
  @moduledoc """
  Checks that do not depend on the model behaving:

    * every `source_text` is found in the script, in order (others are dropped with a warning)
    * `gap_ms` is clamped to #{-600}..#{3000}; overlap is only kept between different speakers
    * script text no line covers is reported (`Promptly.Analysis.Coverage`)
    * `spoken_text` that looks like it adds, drops or rewords words (not just expands or
      respells) is flagged
  """
  alias Promptly.Analysis.{Coverage, Diff, Schema}

  @abbreviations ~w(Dr Mr Mrs Ms St Jr Sr Prof Mt vs etc eg ie No)

  @type result :: %{lines: [map()], warnings: [String.t()], coverage: [Coverage.entry()]}

  @spec run(String.t(), [map()], [String.t()]) :: result
  def run(script, lines, character_names) do
    {kept, spans, warnings} = locate_all(script, lines)
    kept = clamp_gaps(kept)
    coverage = Coverage.report(script, spans, character_names)

    coverage_warnings =
      for %{type: :missing, text: t} <- coverage,
          do: "Script text not covered by any line: #{inspect(truncate(t, 160))}"

    wording =
      kept
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {line, n} -> wording_warnings(line, n) end)

    %{lines: kept, warnings: warnings ++ coverage_warnings ++ wording, coverage: coverage}
  end

  # -- locate ------------------------------------------------------------------

  defp locate_all(script, lines) do
    {kept, spans, warnings, _cursor} =
      Enum.reduce(lines, {[], [], [], 0}, fn line, {kept, spans, warns, cursor} ->
        case locate(script, line, cursor) do
          {:ok, start, len, line} ->
            {[line | kept], [{start, len} | spans], warns, start + len}

          {:error, reason} ->
            warn =
              "Dropped a line that #{reason}: #{inspect(truncate(line.source_text, 120))}"

            {kept, spans, [warn | warns], cursor}
        end
      end)

    {Enum.reverse(kept), Enum.reverse(spans), Enum.reverse(warnings)}
  end

  defp locate(script, %{kind: :speech} = line, cursor) do
    rest = binary_part(script, cursor, byte_size(script) - cursor)

    case find(rest, line.source_text) do
      {pos, len} ->
        {:ok, cursor + pos, len, %{line | source_text: binary_part(rest, pos, len)}}

      nil ->
        if find(script, line.source_text),
          do: {:error, "is out of order in the script"},
          else: {:error, "is not in the script"}
    end
  end

  defp locate(script, %{kind: :cue} = line, cursor) do
    rest = binary_part(script, cursor, byte_size(script) - cursor)
    name = cue_name(line.source_text)

    result =
      (name != String.trim(line.source_text) && find_exact(rest, String.trim(line.source_text))) ||
        find_ci(rest, "[\\[\\(\\*<{_]\\s*#{Regex.escape(name)}\\s*[\\]\\)\\*>}_]") ||
        find_ci(rest, Regex.escape(name))

    case {name, result} do
      {"", _} ->
        {:error, "is an empty cue"}

      {_, {pos, len}} ->
        {:ok, cursor + pos, len, %{line | source_text: name}}

      {_, nil} ->
        if find_ci(script, Regex.escape(name)),
          do: {:error, "(cue) is out of order in the script"},
          else: {:error, "(cue) is not in the script"}
    end
  end

  # Exact match first, then whitespace-tolerant.
  defp find(haystack, needle) do
    case find_exact(haystack, needle) do
      nil ->
        case String.split(needle) do
          [] ->
            nil

          tokens ->
            find_ci(haystack, tokens |> Enum.map(&Regex.escape/1) |> Enum.join("\\s+"), "u")
        end

      found ->
        found
    end
  end

  defp find_exact(haystack, needle) do
    if String.trim(needle) == "" do
      nil
    else
      case :binary.match(haystack, needle) do
        :nomatch -> nil
        found -> found
      end
    end
  end

  defp find_ci(haystack, pattern, opts \\ "iu") do
    case Regex.run(Regex.compile!(pattern, opts), haystack, return: :index) do
      [{pos, len} | _] -> {pos, len}
      nil -> nil
    end
  end

  defp cue_name(source) do
    source
    |> String.trim()
    |> String.replace(~r/^[\[\(\*<{_]+|[\]\)\*>}_]+$/u, "")
    |> String.trim()
  end

  # -- gaps --------------------------------------------------------------------

  defp clamp_gaps(lines) do
    {out, _} =
      Enum.map_reduce(lines, nil, fn line, prev ->
        gap = line.gap_ms |> max(Schema.min_gap()) |> min(Schema.max_gap())

        gap =
          if gap < 0 and not overlap_ok?(prev, line), do: 0, else: gap

        {%{line | gap_ms: gap}, line}
      end)

    out
  end

  defp overlap_ok?(%{kind: :speech, character: a}, %{kind: :speech, character: b}), do: a != b
  defp overlap_ok?(_, _), do: false

  # -- wording -----------------------------------------------------------------

  @doc """
  Warnings for one speech line whose `spoken_text` seems to add, drop or reword words. `n` is
  the 1-based line number used in the message.
  """
  def wording_warnings(%{kind: :speech} = line, n) do
    a = norm(line.source_text)
    b = norm(line.spoken_text)
    label = "Line #{n} (#{line.character})"

    hunks =
      a
      |> Diff.words(b)
      |> hunks()
      |> Enum.filter(fn {dels, inss} -> plain_all?(dels) and plain_all?(inss) end)
      |> Enum.map(fn
        {[], inss} -> "adds #{quote_words(inss)}"
        {dels, []} -> "drops #{quote_words(dels)}"
        {dels, inss} -> "changes #{quote_words(dels)} to #{quote_words(inss)}"
      end)

    hunk_warnings =
      if hunks == [],
        do: [],
        else: [
          "#{label}: spoken text #{Enum.join(hunks, "; ")}. Check that this is only a respelling."
        ]

    na = length(String.split(a))
    nb = length(String.split(b))

    ratio_warnings =
      cond do
        na >= 4 and nb * 2 < na ->
          ["#{label}: spoken text has far fewer words (#{nb}) than the script (#{na})."]

        nb > na * 4 + 8 ->
          ["#{label}: spoken text has far more words (#{nb}) than the script (#{na})."]

        true ->
          []
      end

    hunk_warnings ++ ratio_warnings
  end

  def wording_warnings(_, _), do: []

  # Words reduced to comparable form: no edge punctuation, hyphens as spaces.
  defp norm(text) do
    (text || "")
    |> String.replace("’", "'")
    |> String.replace(~r/[-–—_\/]/u, " ")
    |> String.split()
    |> Enum.map(&String.replace(&1, ~r/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/u, ""))
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  # [{del_words, ins_words}] for every changed hunk.
  defp hunks(segments) do
    segments
    |> Enum.chunk_by(fn {op, _} -> op == :eq end)
    |> Enum.reject(fn [{op, _} | _] -> op == :eq end)
    |> Enum.map(fn run ->
      dels = for {:del, t} <- run, w <- String.split(t), do: w
      inss = for {:ins, t} <- run, w <- String.split(t), do: w
      {dels, inss}
    end)
  end

  defp plain_all?(words), do: Enum.all?(words, &plain?/1)

  defp plain?(word) do
    word not in @abbreviations and Regex.match?(~r/^\p{L}[\p{Ll}']*$/u, word)
  end

  defp quote_words(words), do: inspect(Enum.join(words, " "))

  defp truncate(text, max) do
    if String.length(text) > max, do: String.slice(text, 0, max) <> "…", else: text
  end
end
