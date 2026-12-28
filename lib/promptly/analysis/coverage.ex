defmodule Promptly.Analysis.Coverage do
  @moduledoc """
  Reports script text that no line covers.

  Entries are `%{type: :note | :missing, reason: atom, text: String.t(), offset: integer}`.

  * `:note` entries are expected leftovers: speaker labels, stage directions (which became
    delivery notes or cues) and non-dialogue lead-in text. They are reported but are not errors.
  * `:missing` entries are text that looks like it should have been spoken, e.g. a dropped line.
  """

  @direction ~r/\([^()\n]*\)|\[[^\[\]\n]*\]|\*[^*\n]+\*/u
  @label_only ~r/^[\*_\[]*\p{L}[\p{L}\p{N} .'_-]{0,40}[\*_\]]*(\s*\([^)]*\))?[\*_\]]*\s*:[\*_]*$/u

  @type entry :: %{
          type: :note | :missing,
          reason: :speaker_label | :stage_direction | :lead_in | :text,
          text: String.t(),
          offset: non_neg_integer()
        }

  @doc """
  `spans` are `{byte_offset, byte_length}` of the script text the kept lines cover, in script
  order. `names` are the character names (used to tell a dropped `Name: text` line from a heading).
  """
  @spec report(String.t(), [{non_neg_integer(), non_neg_integer()}], [String.t()]) :: [entry]
  def report(script, spans, names) do
    size = byte_size(script)

    {gaps, cursor} =
      Enum.reduce(spans, {[], 0}, fn {start, len}, {acc, cursor} ->
        {[{cursor, start, position(acc)} | acc], max(cursor, start + len)}
      end)

    gaps = Enum.reverse([{cursor, size, :tail} | gaps])
    name_re = names_regex(names)

    gaps
    |> Enum.flat_map(fn {from, to, pos} ->
      if to > from do
        classify(binary_part(script, from, to - from), from, pos, name_re)
      else
        []
      end
    end)
  end

  defp position([]), do: :lead_in
  defp position(_), do: :between

  defp names_regex([]), do: nil

  defp names_regex(names) do
    alt = names |> Enum.map(&Regex.escape/1) |> Enum.join("|")

    Regex.compile!(
      "^[\\*_\\[]*(?:#{alt})[\\*_\\]]*(\\s*\\([^)]*\\))?[\\*_\\]]*\\s*:[\\*_]*\\s*\\S",
      "iu"
    )
  end

  defp classify(text, offset, pos, name_re) do
    text
    |> String.split("\n")
    |> Enum.flat_map(fn line ->
      trimmed = String.trim(line)

      cond do
        trimmed == "" -> []
        true -> classify_line(trimmed, offset, pos, name_re)
      end
    end)
  end

  defp classify_line(line, offset, pos, name_re) do
    if Regex.match?(@label_only, line) do
      [note(:speaker_label, line, offset)]
    else
      dirs = @direction |> Regex.scan(line) |> List.flatten()
      rest = @direction |> Regex.replace(line, " ") |> String.trim()
      dir_notes = Enum.map(dirs, &note(:stage_direction, &1, offset))

      cond do
        rest == "" ->
          dir_notes

        Regex.match?(@label_only, rest) ->
          dir_notes ++ [note(:speaker_label, rest, offset)]

        name_re && Regex.match?(name_re, rest) ->
          dir_notes ++ [missing(String.trim(line), offset)]

        pos == :lead_in ->
          dir_notes ++ [note(:lead_in, rest, offset)]

        true ->
          dir_notes ++ [missing(rest, offset)]
      end
    end
  end

  defp note(reason, text, offset), do: %{type: :note, reason: reason, text: text, offset: offset}
  defp missing(text, offset), do: %{type: :missing, reason: :text, text: text, offset: offset}
end
