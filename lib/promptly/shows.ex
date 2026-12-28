defmodule Promptly.Shows do
  @moduledoc """
  Shows and pronunciations.

  Pronunciation lists apply only to the text sent to TTS. A show's entry beats the shared entry
  for the same term (case-insensitive).
  """
  import Ecto.Query

  alias Promptly.Repo
  alias Promptly.Episodes.Episode
  alias Promptly.Library.CueMemory
  alias Promptly.Shows.{Pronunciation, Show}
  alias Promptly.Voices.CastMemory

  ## Shows

  def list_shows,
    do: Repo.all(from s in Show, order_by: [asc: fragment("lower(?)", s.name), asc: s.id])

  def list_publishable do
    Repo.all(
      from s in Show,
        where: s.publishable == true,
        order_by: [asc: fragment("lower(?)", s.name), asc: s.id]
    )
  end

  def get_show(id), do: Show |> Repo.get(id) |> preload_clips()
  def get_show!(id), do: Show |> Repo.get!(id) |> preload_clips()
  def get_show_by_slug(slug), do: Show |> Repo.get_by(slug: slug) |> preload_clips()

  defp preload_clips(nil), do: nil
  defp preload_clips(show), do: Repo.preload(show, [:intro_clip, :outro_clip], force: true)

  def change_show(%Show{} = show, attrs \\ %{}), do: show_changeset(show, attrs)

  @doc "Create a show. The slug is generated from the name (and made unique) unless given."
  def create_show(attrs) do
    attrs = stringify(attrs)
    name = attrs["name"] |> to_string() |> String.trim()

    attrs =
      case slugify(attrs["slug"]) do
        "" -> Map.put(attrs, "slug", unique_slug(slugify(name)))
        slug -> Map.put(attrs, "slug", slug)
      end

    with {:ok, show} <- %Show{} |> show_changeset(attrs) |> Repo.insert(),
         do: {:ok, preload_clips(show)}
  end

  @doc "Update a show. The slug (the feed URL) only changes when a new slug is given."
  def update_show(%Show{} = show, attrs) do
    attrs = attrs |> stringify() |> Map.drop(["id"])

    attrs =
      case Map.fetch(attrs, "slug") do
        {:ok, slug} ->
          if slugify(slug) == "",
            do: Map.delete(attrs, "slug"),
            else: Map.put(attrs, "slug", slugify(slug))

        :error ->
          attrs
      end

    with {:ok, updated} <- show |> show_changeset(attrs) |> Repo.update(),
         do: {:ok, preload_clips(updated)}
  end

  defp show_changeset(show, attrs) do
    show
    |> Show.changeset(attrs)
    |> Ecto.Changeset.update_change(:name, &String.trim/1)
    |> Ecto.Changeset.validate_required([:name, :slug])
    |> Ecto.Changeset.unique_constraint(:slug)
    |> validate_clip(:intro_clip_id)
    |> validate_clip(:outro_clip_id)
  end

  # ecto_sqlite3 cannot map foreign key errors to changeset errors, so check existence ourselves.
  defp validate_clip(changeset, field) do
    Ecto.Changeset.validate_change(changeset, field, fn _, id ->
      if is_nil(id) or Repo.exists?(from c in Promptly.Library.Clip, where: c.id == ^id),
        do: [],
        else: [{field, "does not exist"}]
    end)
  end

  def set_intro_clip(%Show{} = show, clip_id), do: update_show(show, %{intro_clip_id: clip_id})
  def set_outro_clip(%Show{} = show, clip_id), do: update_show(show, %{outro_clip_id: clip_id})

  @doc """
  Delete a show. Its episodes become numberless one-offs; its pronunciations, cast memory and cue
  memory are deleted (not turned into shared ones).
  """
  def delete_show(%Show{} = show) do
    Repo.transaction(fn ->
      Repo.update_all(from(e in Episode, where: e.show_id == ^show.id),
        set: [show_id: nil, number: nil, one_off: true]
      )

      Repo.delete_all(from p in Pronunciation, where: p.show_id == ^show.id)
      Repo.delete_all(from m in CastMemory, where: m.show_id == ^show.id)
      Repo.delete_all(from m in CueMemory, where: m.show_id == ^show.id)

      case Repo.delete(show) do
        {:ok, deleted} -> deleted
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc ~s|"Backyard Astronomy!" -> "backyard-astronomy"; blank/nil -> "".|
  def slugify(nil), do: ""

  def slugify(text) do
    text
    |> to_string()
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
  end

  defp unique_slug(""), do: unique_slug("show")

  defp unique_slug(base) do
    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn
      1 -> base
      n -> "#{base}-#{n}"
    end)
    |> Enum.find(&(not Repo.exists?(from s in Show, where: s.slug == ^&1)))
  end

  ## Pronunciations

  @doc "Entries of one list; `nil` is the shared list."
  def list_pronunciations(show_id) do
    query = from p in Pronunciation, order_by: [asc: fragment("lower(?)", p.term), asc: p.id]

    if show_id,
      do: Repo.all(where(query, [p], p.show_id == ^show_id)),
      else: Repo.all(where(query, [p], is_nil(p.show_id)))
  end

  def get_pronunciation!(id), do: Repo.get!(Pronunciation, id)

  def change_pronunciation(%Pronunciation{} = p, attrs \\ %{}), do: pron_changeset(p, attrs)

  def create_pronunciation(attrs), do: %Pronunciation{} |> pron_changeset(attrs) |> Repo.insert()

  def update_pronunciation(%Pronunciation{} = p, attrs),
    do: p |> pron_changeset(attrs) |> Repo.update()

  def delete_pronunciation(%Pronunciation{} = p), do: Repo.delete(p)

  defp pron_changeset(p, attrs) do
    p
    |> Pronunciation.changeset(attrs)
    |> Ecto.Changeset.update_change(:term, &String.trim/1)
    |> Ecto.Changeset.update_change(:spoken, &String.trim/1)
    |> Ecto.Changeset.validate_required([:term, :spoken])
    |> validate_term_unique()
  end

  defp validate_term_unique(changeset) do
    term = Ecto.Changeset.get_field(changeset, :term)
    show_id = Ecto.Changeset.get_field(changeset, :show_id)
    id = changeset.data.id

    if is_binary(term) and term != "" do
      query =
        from p in Pronunciation, where: fragment("lower(?)", p.term) == ^String.downcase(term)

      query =
        if show_id,
          do: where(query, [p], p.show_id == ^show_id),
          else: where(query, [p], is_nil(p.show_id))

      query = if id, do: where(query, [p], p.id != ^id), else: query

      if Repo.exists?(query),
        do: Ecto.Changeset.add_error(changeset, :term, "already exists in this list"),
        else: changeset
    else
      changeset
    end
  end

  @doc """
  The effective pronunciations for a show (`nil` = shared list only) as `[{term, spoken}]`.
  A show entry beats a shared one with the same term (case-insensitive). Longest terms come
  first so a longer term is replaced before any shorter one inside it.
  """
  def pronunciation_map(show_id) do
    shared = list_pronunciations(nil)
    own = if show_id, do: list_pronunciations(show_id), else: []

    (shared ++ own)
    |> Enum.reduce(%{}, fn p, acc -> Map.put(acc, String.downcase(p.term), {p.term, p.spoken}) end)
    |> Map.values()
    |> Enum.sort_by(fn {term, _} -> {-String.length(term), String.downcase(term)} end)
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
