defmodule Promptly.Rendering.Pronunciation do
  @moduledoc """
  Pronunciation replacements. They are applied only to the text sent to the TTS,
  never to stored lines, recordings or show notes.
  """
  import Kernel, except: [apply: 2]
  import Ecto.Query

  alias Promptly.Repo
  alias Promptly.Shows.Pronunciation, as: Entry

  @doc """
  Replace whole-word, case-insensitive matches of each term by its spoken form.
  Longer terms win over shorter ones. Replacements are not rescanned.
  """
  @spec apply(String.t(), [{String.t(), String.t()}]) :: String.t()
  def apply(text, entries) do
    entries =
      entries
      |> Enum.map(fn {term, spoken} -> {String.trim(term || ""), spoken || ""} end)
      |> Enum.reject(fn {term, _} -> term == "" end)

    if entries == [] do
      text
    else
      lookup = Map.new(entries, fn {term, spoken} -> {String.downcase(term), spoken} end)

      alternation =
        entries
        |> Enum.map(&elem(&1, 0))
        |> Enum.uniq_by(&String.downcase/1)
        |> Enum.sort_by(&String.length/1, :desc)
        |> Enum.map_join("|", &Regex.escape/1)

      regex = Regex.compile!("(?<![\\p{L}\\p{N}_])(?:#{alternation})(?![\\p{L}\\p{N}_])", "iu")
      Regex.replace(regex, text, fn match -> Map.get(lookup, String.downcase(match), match) end)
    end
  end

  @doc """
  The effective list for a show: shared entries plus the show's own, where a show entry
  beats a shared one for the same term (case-insensitive). `show_id` may be `nil`.
  Returns `[%{term:, spoken:, scope: :show | :shared}]`.
  """
  @spec list_for(integer() | nil) :: [%{term: String.t(), spoken: String.t(), scope: atom()}]
  def list_for(show_id) do
    query =
      if show_id do
        from p in Entry, where: is_nil(p.show_id) or p.show_id == ^show_id
      else
        from p in Entry, where: is_nil(p.show_id)
      end

    query
    |> order_by([p], asc: p.id)
    |> Repo.all()
    |> Enum.filter(&(String.trim(&1.term || "") != ""))
    |> Enum.sort_by(&(not is_nil(&1.show_id)))
    |> Enum.reduce(%{}, fn p, acc ->
      scope = if p.show_id, do: :show, else: :shared

      Map.put(acc, String.downcase(String.trim(p.term)), %{
        term: String.trim(p.term),
        spoken: p.spoken || "",
        scope: scope
      })
    end)
    |> Map.values()
    |> Enum.sort_by(& &1.term)
  end

  @doc "`list_for/1` as `{term, spoken}` tuples for `apply/2`."
  @spec entries_for(integer() | nil) :: [{String.t(), String.t()}]
  def entries_for(show_id), do: show_id |> list_for() |> Enum.map(&{&1.term, &1.spoken})
end
