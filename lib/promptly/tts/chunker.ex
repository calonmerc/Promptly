defmodule Promptly.TTS.Chunker do
  @moduledoc """
  Splits text for the Studio's 4096-character `input` limit.

  Text is cut at sentence ends and sentences are packed greedily into chunks of at most
  `@max` characters. Only a single sentence longer than the limit is hard-wrapped (at the last
  whitespace before the limit, or exactly at the limit when it has none). Lengths count Unicode
  codepoints, which is what the Studio counts.
  """

  @max 4096

  def max_length, do: @max

  @doc "Split `text` into chunks of at most 4096 characters. Blank text gives `[]`."
  @spec split(String.t(), pos_integer()) :: [String.t()]
  def split(text, max \\ @max) when is_binary(text) do
    text = String.trim(text)

    cond do
      text == "" -> []
      len(text) <= max -> [text]
      true -> text |> sentences() |> Enum.flat_map(&wrap(&1, max)) |> pack(max)
    end
  end

  # Split after . ! ? … (plus any closing quotes/brackets) followed by whitespace.
  defp sentences(text) do
    Regex.split(~r/(?<=[.!?…]|[.!?…]["'”’)\]])\s+/u, text, trim: true)
  end

  defp wrap(sentence, max) do
    if len(sentence) <= max,
      do: [sentence],
      else: hard_wrap(String.to_charlist(sentence), max, [])
  end

  defp hard_wrap(chars, max, acc) do
    if length(chars) <= max do
      Enum.reverse([to_string(chars) |> String.trim() | acc]) |> Enum.reject(&(&1 == ""))
    else
      {head, tail} = Enum.split(chars, max)
      {keep, rest} = break_at_space(head, tail)
      hard_wrap(rest, max, [String.trim(to_string(keep)) | acc])
    end
  end

  # Prefer to cut at the last whitespace inside `head`; otherwise cut exactly at the limit.
  defp break_at_space(head, tail) do
    case head |> Enum.reverse() |> Enum.split_while(&(not whitespace?(&1))) do
      {_word_rev, []} ->
        {head, tail}

      {word_rev, [_space | before_rev]} when before_rev != [] ->
        {Enum.reverse(before_rev), Enum.reverse(word_rev) ++ tail}

      _ ->
        {head, tail}
    end
  end

  defp whitespace?(c), do: c in [?\s, ?\t, ?\n, ?\r]

  defp pack(parts, max) do
    parts
    |> Enum.reduce([], fn part, acc ->
      case acc do
        [current | rest] ->
          if len(current) + 1 + len(part) <= max,
            do: [current <> " " <> part | rest],
            else: [part, current | rest]

        [] ->
          [part]
      end
    end)
    |> Enum.reverse()
  end

  defp len(s), do: s |> String.to_charlist() |> length()
end
