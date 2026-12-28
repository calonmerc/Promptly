defmodule Promptly.Analysis.Chunker do
  @moduledoc """
  Splits long scripts on speaker turns so each piece fits in one model reply.

  Sizes are estimated in characters (`max_chars`). A chunk is always a run of whole turns where
  possible; a single turn that is too long is split at line ends, then at sentence ends.
  """

  @label ~r/^[\*_\[]*\p{L}[\p{L}\p{N} .'_-]{0,30}[\*_\]]*(\s*\([^)]*\))?[\*_\]]*\s*:/u

  @doc "Split `script` into chunks of at most about `max_chars` characters."
  @spec chunks(String.t(), pos_integer()) :: [String.t()]
  def chunks(script, max_chars) do
    if String.length(script) <= max_chars do
      [String.trim(script)]
    else
      script
      |> units(:turn)
      |> Enum.flat_map(&shrink(&1, max_chars))
      |> pack(max_chars)
    end
  end

  @doc """
  Split one chunk in two near its middle (for a truncated reply). `{:error, :indivisible}` when
  there is nothing left to split on.
  """
  @spec split(String.t()) :: {:ok, [String.t()]} | {:error, :indivisible}
  def split(text) do
    Enum.find_value([:turn, :line, :sentence], {:error, :indivisible}, fn level ->
      case units(text, level) do
        [_, _ | _] = units -> {:ok, halves(units)}
        _ -> nil
      end
    end)
  end

  @doc "True when the line starts like `Name:` or `**Name (tone):**`."
  def label_line?(line), do: Regex.match?(@label, String.trim_leading(line))

  # -- units -------------------------------------------------------------------

  defp units(text, :turn) do
    text
    |> String.split("\n")
    |> Enum.reduce({[], [], false}, fn line, {done, current, prev_blank} ->
      blank = String.trim(line) == ""
      has_content = Enum.any?(current, &(String.trim(&1) != ""))
      starts_new = not blank and has_content and (prev_blank or label_line?(line))

      if starts_new do
        {[Enum.reverse(current) | done], [line], false}
      else
        {done, [line | current], blank}
      end
    end)
    |> then(fn {done, current, _} -> Enum.reverse([Enum.reverse(current) | done]) end)
    |> Enum.map(&Enum.join(&1, "\n"))
    |> Enum.reject(&(String.trim(&1) == ""))
  end

  defp units(text, :line) do
    text |> String.split("\n") |> Enum.reject(&(String.trim(&1) == ""))
  end

  defp units(text, :sentence) do
    text
    |> String.split(~r/(?<=[.!?])\s+/u, trim: true)
    |> Enum.reject(&(String.trim(&1) == ""))
  end

  defp shrink(unit, max) do
    cond do
      String.length(unit) <= max -> [unit]
      true -> unit |> units(:line) |> Enum.flat_map(&shrink_line(&1, max))
    end
  end

  defp shrink_line(line, max) do
    if String.length(line) <= max, do: [line], else: units(line, :sentence)
  end

  defp pack(units, max) do
    units
    |> Enum.reduce([], fn unit, acc ->
      case acc do
        [current | rest] ->
          if String.length(current) + 1 + String.length(unit) <= max,
            do: [current <> "\n" <> unit | rest],
            else: [unit | acc]

        [] ->
          [unit]
      end
    end)
    |> Enum.reverse()
    |> Enum.map(&String.trim/1)
  end

  defp halves(units) do
    total = units |> Enum.map(&String.length/1) |> Enum.sum()

    {first, _, _} =
      Enum.reduce(units, {[], 0, false}, fn u, {acc, size, done} ->
        if done or (acc != [] and size >= total / 2),
          do: {acc, size, true},
          else: {[u | acc], size + String.length(u), false}
      end)

    first = first |> Enum.reverse() |> Enum.take(length(units) - 1)
    rest = Enum.drop(units, length(first))
    [first, rest] |> Enum.map(&(&1 |> Enum.join("\n") |> String.trim()))
  end
end
