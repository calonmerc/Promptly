defmodule Promptly.Episodes.Metadata do
  @moduledoc """
  The effective title, author, author email, explicit flag and cover style of an episode.

  A field left blank on the episode inherits from its parent:

    * an episode in a show: the show's value, then the system defaults (the one-offs settings)
    * a one-off: the system defaults

  `resolve/1` returns, per field, `%{value: v, source: :episode | :show | :system | nil}`.
  `parent/1` returns the same shape for what the field would be if the episode's own value
  were blank (used for the "leave blank to use ..." hints).
  """
  alias Promptly.{Repo, Settings}
  alias Promptly.Episodes.Episode

  @fields ~w(title author author_email explicit cover_style)a

  def fields, do: @fields

  @type entry :: %{value: term(), source: :episode | :show | :system | nil}

  @spec resolve(Episode.t()) :: %{atom() => entry}
  def resolve(%Episode{} = episode) do
    parent = parent(episode)

    Map.new(@fields, fn field ->
      own = Map.get(episode, field)

      if present?(own),
        do: {field, %{value: own, source: :episode}},
        else: {field, Map.fetch!(parent, field)}
    end)
  end

  @doc "Convenience: just the values."
  @spec values(Episode.t()) :: %{atom() => term()}
  def values(%Episode{} = episode),
    do: episode |> resolve() |> Map.new(fn {k, v} -> {k, v.value} end)

  @spec parent(Episode.t()) :: %{atom() => entry}
  def parent(%Episode{} = episode) do
    episode = Repo.preload(episode, :show)
    settings = Settings.get()
    show = episode.show

    %{
      # An episode's title has no "parent title"; blank falls back to the show or feed name.
      title:
        pick([
          {:show, show && show.name},
          {:system, settings.oneoffs_title}
        ]),
      author: pick([{:show, show && show.author}, {:system, settings.oneoffs_author}]),
      author_email:
        pick([{:show, show && show.owner_email}, {:system, settings.oneoffs_owner_email}]),
      explicit: pick_bool(show, settings),
      cover_style:
        pick([{:show, show && show.cover_style}, {:system, settings.oneoffs_cover_style}])
    }
  end

  # An episode in a show uses the show's flag; the show's flag is always set (true/false).
  defp pick_bool(nil, settings), do: %{value: settings.oneoffs_explicit == true, source: :system}
  defp pick_bool(show, _settings), do: %{value: show.explicit == true, source: :show}

  defp pick(candidates) do
    case Enum.find(candidates, fn {_source, value} -> present?(value) end) do
      {source, value} -> %{value: value, source: source}
      nil -> %{value: nil, source: nil}
    end
  end

  defp present?(nil), do: false
  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_), do: true
end
