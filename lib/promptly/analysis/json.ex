defmodule Promptly.Analysis.Json do
  @moduledoc """
  Pulls a JSON object out of model output: plain JSON, JSON inside code fences, or JSON
  surrounded by prose.
  """

  @spec extract(String.t()) :: {:ok, map() | list()} | {:error, String.t()}
  def extract(text) when is_binary(text) do
    trimmed = String.trim(text)

    with :error <- decode(trimmed),
         :error <- first_ok(fenced_blocks(trimmed)),
         :error <- first_ok(balanced_candidates(trimmed)) do
      {:error, "the reply did not contain valid JSON"}
    else
      {:ok, value} -> {:ok, value}
    end
  end

  defp decode(s) do
    case Jason.decode(s) do
      {:ok, v} when is_map(v) or is_list(v) -> {:ok, v}
      _ -> :error
    end
  end

  defp first_ok(candidates) do
    Enum.find_value(candidates, :error, fn c ->
      case decode(String.trim(c)) do
        {:ok, v} -> {:ok, v}
        :error -> nil
      end
    end)
  end

  defp fenced_blocks(text) do
    ~r/```[a-zA-Z0-9_-]*[ \t]*\r?\n(.*?)```/s
    |> Regex.scan(text, capture: :all_but_first)
    |> List.flatten()
  end

  # Every `{` that starts a balanced `{...}` (strings and escapes respected).
  defp balanced_candidates(text) do
    text
    |> :binary.matches("{")
    |> Enum.flat_map(fn {pos, _} ->
      rest = binary_part(text, pos, byte_size(text) - pos)

      case balanced_end(rest, 0, 0, false, false) do
        nil -> []
        len -> [binary_part(rest, 0, len)]
      end
    end)
  end

  defp balanced_end(<<>>, _i, _depth, _in_str, _esc), do: nil

  defp balanced_end(<<c, rest::binary>>, i, depth, in_str, esc) do
    cond do
      in_str and esc -> balanced_end(rest, i + 1, depth, true, false)
      in_str and c == ?\\ -> balanced_end(rest, i + 1, depth, true, true)
      in_str and c == ?" -> balanced_end(rest, i + 1, depth, false, false)
      in_str -> balanced_end(rest, i + 1, depth, true, false)
      c == ?" -> balanced_end(rest, i + 1, depth, true, false)
      c == ?{ -> balanced_end(rest, i + 1, depth + 1, false, false)
      c == ?} and depth == 1 -> i + 1
      c == ?} -> balanced_end(rest, i + 1, depth - 1, false, false)
      true -> balanced_end(rest, i + 1, depth, false, false)
    end
  end
end
