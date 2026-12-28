defmodule Promptly.Analysis.Diff do
  @moduledoc """
  Word diff between a line's `source_text` and `spoken_text`, for the review UI.
  """

  @type op :: :eq | :del | :ins

  @doc """
  Diff on whitespace-separated words. Returns segments `{op, text}`; consecutive words with the
  same op are joined with a space. Within a changed hunk deletions come before insertions.

      iex> Promptly.Analysis.Diff.words("cost $100 today", "cost one hundred dollars today")
      [{:eq, "cost"}, {:del, "$100"}, {:ins, "one hundred dollars"}, {:eq, "today"}]
  """
  @spec words(String.t() | nil, String.t() | nil) :: [{op, String.t()}]
  def words(source, spoken) do
    a = tokens(source)
    b = tokens(spoken)

    a
    |> diff(b)
    |> group()
  end

  @doc "True when `spoken` differs from `source` by at least one word."
  def changed?(source, spoken), do: Enum.any?(words(source, spoken), fn {op, _} -> op != :eq end)

  defp tokens(nil), do: []
  defp tokens(text), do: String.split(text)

  # Token-level ops [{op, token}] from an LCS table.
  defp diff(a, b) do
    at = List.to_tuple(a)
    bt = List.to_tuple(b)
    table = table(at, bt)
    walk(at, bt, table, 0, 0, [])
  end

  defp table(a, b) do
    n = tuple_size(a)
    m = tuple_size(b)
    last = :erlang.make_tuple(m + 1, 0)

    rows =
      Enum.reduce((n - 1)..0//-1, [last], fn i, [next | _] = acc ->
        ai = elem(a, i)

        values =
          Enum.reduce((m - 1)..0//-1, [0], fn j, [right | _] = row ->
            v =
              if ai == elem(b, j),
                do: elem(next, j + 1) + 1,
                else: max(elem(next, j), right)

            [v | row]
          end)

        [List.to_tuple(values) | acc]
      end)

    List.to_tuple(rows)
  end

  defp walk(a, b, t, i, j, acc) do
    n = tuple_size(a)
    m = tuple_size(b)

    cond do
      i == n and j == m ->
        Enum.reverse(acc)

      i < n and j < m and elem(a, i) == elem(b, j) ->
        walk(a, b, t, i + 1, j + 1, [{:eq, elem(a, i)} | acc])

      i < n and (j == m or elem(elem(t, i + 1), j) >= elem(elem(t, i), j + 1)) ->
        walk(a, b, t, i + 1, j, [{:del, elem(a, i)} | acc])

      true ->
        walk(a, b, t, i, j + 1, [{:ins, elem(b, j)} | acc])
    end
  end

  defp group(ops) do
    ops
    |> Enum.chunk_by(fn {op, _} -> op == :eq end)
    |> Enum.flat_map(fn
      [{:eq, _} | _] = run ->
        [{:eq, join(run)}]

      run ->
        dels = for {:del, t} <- run, do: t
        inss = for {:ins, t} <- run, do: t

        Enum.reject([{:del, Enum.join(dels, " ")}, {:ins, Enum.join(inss, " ")}], fn {_, t} ->
          t == ""
        end)
    end)
  end

  defp join(run), do: run |> Enum.map(&elem(&1, 1)) |> Enum.join(" ")
end
