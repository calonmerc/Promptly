defmodule Promptly.Rendering.Chunking do
  @moduledoc "Split long text for the TTS limit (4096 chars), preferring sentence ends."

  @max 4096
  @sentence_end ~r/(?<=[.!?…])\s+|(?<=[.!?…]["'”’)\]])\s+|\n+/u

  @spec max_chars() :: pos_integer()
  def max_chars, do: @max

  @doc "Chunks of at most `max` characters. Short text comes back as a single chunk."
  @spec split(String.t(), pos_integer()) :: [String.t()]
  def split(text, max \\ @max) do
    text = String.trim(text)

    cond do
      text == "" -> []
      String.length(text) <= max -> [text]
      true -> text |> sentences(max) |> pack(max, [])
    end
  end

  defp sentences(text, max) do
    @sentence_end
    |> Regex.split(text, trim: true)
    |> Enum.flat_map(&break_long(&1, max))
  end

  # A single sentence longer than max: break at the last space, or hard-cut.
  defp break_long(s, max) do
    if String.length(s) <= max do
      [s]
    else
      {head, rest} = String.split_at(s, max)

      case last_space(head) do
        nil ->
          [head | break_long(rest, max)]

        idx ->
          {keep, carry} = String.split_at(head, idx)
          [String.trim(keep) | break_long(String.trim_leading(carry <> rest), max)]
      end
    end
  end

  defp last_space(head) do
    head
    |> String.graphemes()
    |> Enum.with_index()
    |> Enum.filter(fn {g, i} -> i > 0 and String.trim(g) == "" end)
    |> List.last()
    |> case do
      nil -> nil
      {_, i} -> i
    end
  end

  defp pack([], _max, acc), do: Enum.reverse(acc)
  defp pack([s | rest], max, []), do: pack(rest, max, [s])

  defp pack([s | rest], max, [cur | acc]) do
    if String.length(cur) + 1 + String.length(s) <= max do
      pack(rest, max, [cur <> " " <> s | acc])
    else
      pack(rest, max, [s, cur | acc])
    end
  end
end
