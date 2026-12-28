defmodule Promptly.Episodes do
  @moduledoc """
  Episodes, their characters and lines.

  Status flow: `"draft"` -> `"analyzed"` -> `"cast"` -> `"reviewed"` -> `"rendered"`.

  Recording files are stored by `Promptly.Rendering` as paths relative to `Paths.dir("recordings")`
  (version files relative to `Paths.dir("versions")`); absolute paths inside `DATA_DIR` also work.
  """
  import Ecto.Query

  alias Promptly.{Library, Paths, Repo}
  alias Promptly.Episodes.{AiResponse, Character, Episode, Line}
  alias Promptly.Publishing.Publication
  alias Promptly.Rendering.{Recording, Version}

  @statuses ~w(draft analyzed cast reviewed rendered)
  @kinds ~w(speech cue)
  # Editing any of these makes the existing recording of a line wrong.
  @invalidating ~w(spoken_text character_id delivery kind)a

  def statuses, do: @statuses

  ## Episodes

  @doc "Episodes, newest first, with their show. Options: `:show_id`."
  def list_episodes(opts \\ []) do
    query = from e in Episode, order_by: [desc: e.inserted_at, desc: e.id], preload: :show

    query =
      case Keyword.fetch(opts, :show_id) do
        {:ok, nil} -> where(query, [e], is_nil(e.show_id))
        {:ok, id} -> where(query, [e], e.show_id == ^id)
        :error -> query
      end

    Repo.all(query)
  end

  @doc "An episode with show, characters and ordered lines (each with character and clip), or nil."
  def get_episode(id), do: Episode |> Repo.get(id) |> preload_all()
  def get_episode!(id), do: Episode |> Repo.get!(id) |> preload_all()

  @doc "Reload an episode with all preloads."
  def reload(%Episode{id: id}), do: get_episode!(id)

  defp preload_all(nil), do: nil
  defp preload_all(episode), do: Repo.preload(episode, full_preload(), force: true)

  defp full_preload do
    lines = from l in Line, order_by: [asc: l.position, asc: l.id], preload: [:character, :clip]
    chars = from c in Character, order_by: c.id
    [:show, characters: chars, lines: lines]
  end

  def change_episode(%Episode{} = episode, attrs \\ %{}), do: Episode.changeset(episode, attrs)

  @doc """
  Create a draft. Attrs: `:script` and `:show_id` (nil = one-off). With a show, the number is the
  show's highest number plus one; a one-off has no number and `one_off: true`.
  """
  def create_episode(attrs) do
    script = attr(attrs, :script) || attr(attrs, :source_script)
    show_id = attrs |> attr(:show_id) |> to_id()

    result =
      Repo.transaction(fn ->
        {number, one_off} = if show_id, do: {next_number(show_id), false}, else: {nil, true}

        changeset =
          %Episode{}
          |> Episode.changeset(%{
            source_script: script,
            show_id: show_id,
            number: number,
            one_off: one_off,
            status: "draft"
          })
          |> Ecto.Changeset.validate_required([:source_script])
          |> validate_exists(:show_id, Promptly.Shows.Show)

        case Repo.insert(changeset) do
          {:ok, episode} -> episode
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    with {:ok, episode} <- result, do: {:ok, reload(episode)}
  end

  defp next_number(show_id) do
    max = Repo.one(from e in Episode, where: e.show_id == ^show_id, select: max(e.number))
    (max || 0) + 1
  end

  @doc "Update fields. Changing the show renumbers the episode (or makes it a one-off)."
  def update_episode(%Episode{} = episode, attrs) do
    attrs = attrs |> stringify() |> Map.drop(["id"])

    attrs =
      if Map.has_key?(attrs, "show_id") do
        new_show = to_id(attrs["show_id"])

        cond do
          new_show == episode.show_id ->
            attrs

          new_show == nil ->
            Map.merge(attrs, %{"show_id" => nil, "number" => nil, "one_off" => true})

          true ->
            Map.merge(attrs, %{
              "show_id" => new_show,
              "number" => next_number(new_show),
              "one_off" => false
            })
        end
      else
        attrs
      end

    changeset =
      episode
      |> Episode.changeset(attrs)
      |> Ecto.Changeset.validate_inclusion(:status, @statuses)
      |> validate_exists(:show_id, Promptly.Shows.Show)

    with {:ok, updated} <- Repo.update(changeset), do: {:ok, reload(updated)}
  end

  @doc """
  Delete the episode, its lines, recordings and versions, and the files of the recordings and
  versions. Publication rows are removed too; unpublish first so remote objects are deleted.
  """
  def delete_episode(%Episode{} = episode) do
    recordings =
      Repo.all(
        from r in Recording,
          join: l in Line,
          on: l.id == r.line_id,
          where: l.episode_id == ^episode.id,
          select: r.file
      )

    versions =
      Repo.all(
        from v in Version, where: v.episode_id == ^episode.id, select: [v.mp3_file, v.cover_file]
      )
      |> List.flatten()

    result =
      Repo.transaction(fn ->
        Repo.delete_all(from p in Publication, where: p.episode_id == ^episode.id)

        case Repo.delete(episode) do
          {:ok, deleted} -> deleted
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    with {:ok, _} <- result do
      remove_files("recordings", recordings)
      remove_files("versions", versions)
    end

    result
  end

  ## Analysis

  @doc """
  Store an analysis. `responses` is a list of maps (`:model`, `:request`, `:raw_response`,
  `:parsed`) saved as `ai_responses` rows. Replaces the episode's characters and lines (and the
  recordings of the old lines), sets title, summary, show notes and warnings, and moves the status
  to `"analyzed"`. A speech line naming a character that is not in `characters` creates that
  character. A cue line's `cue_name` is the line's `:cue_name`, else its `source_text` lowercased
  with surrounding brackets/asterisks removed (`"[Music]"` -> `"music"`).
  """
  def save_analysis(%Episode{} = episode, result, responses \\ []) do
    old_files =
      Repo.all(
        from r in Recording,
          join: l in Line,
          on: l.id == r.line_id,
          where: l.episode_id == ^episode.id,
          select: r.file
      )

    tx =
      Repo.transaction(fn ->
        Repo.delete_all(from l in Line, where: l.episode_id == ^episode.id)
        Repo.delete_all(from c in Character, where: c.episode_id == ^episode.id)

        Enum.each(responses, fn resp ->
          attrs = resp |> stringify() |> Map.put("episode_id", episode.id)
          Repo.insert!(AiResponse.changeset(%AiResponse{}, attrs))
        end)

        char_ids =
          result
          |> attr(:characters)
          |> List.wrap()
          |> Enum.reduce(%{}, fn c, acc -> insert_character(episode, c, acc) end)

        result
        |> attr(:lines)
        |> List.wrap()
        |> Enum.with_index(1)
        |> Enum.reduce(char_ids, fn {line, pos}, acc -> insert_line(episode, line, pos, acc) end)

        changes = %{
          title: attr(result, :title),
          summary: attr(result, :summary),
          show_notes: attr(result, :show_notes),
          warnings: result |> attr(:warnings) |> List.wrap() |> Enum.map(&to_string/1),
          status: "analyzed"
        }

        case episode |> Ecto.Changeset.change() |> Episode.changeset(changes) |> Repo.update() do
          {:ok, updated} -> updated
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    with {:ok, updated} <- tx do
      remove_files("recordings", old_files)
      {:ok, reload(updated)}
    end
  end

  defp insert_character(episode, attrs, acc) do
    name = attrs |> attr(:name) |> to_string() |> String.trim()
    key = String.downcase(name)

    if name == "" or Map.has_key?(acc, key) do
      acc
    else
      char =
        %Character{}
        |> Character.changeset(%{
          name: name,
          description: attr(attrs, :description),
          personality: attr(attrs, :personality),
          voice_hint: attr(attrs, :voice_hint),
          episode_id: episode.id
        })
        |> Repo.insert!()

      Map.put(acc, key, char.id)
    end
  end

  defp insert_line(episode, attrs, position, char_ids) do
    kind = attr(attrs, :kind) |> to_string_or_nil()
    name = attr(attrs, :character) |> to_string_or_nil() |> then(&(&1 && String.trim(&1)))
    char_ids = if name in [nil, ""], do: char_ids, else: ensure_character(episode, name, char_ids)

    character_id =
      if name in [nil, ""], do: nil, else: Map.fetch!(char_ids, String.downcase(name))

    source = attr(attrs, :source_text)

    cue_name =
      if kind == "cue",
        do:
          attr(attrs, :cue_name)
          |> to_string_or_nil()
          |> Kernel.||(source)
          |> Library.normalize_cue()

    changeset =
      %Line{}
      |> Line.changeset(%{
        episode_id: episode.id,
        position: position,
        kind: kind,
        cue_name: cue_name,
        character_id: if(kind == "cue", do: nil, else: character_id),
        source_text: source,
        spoken_text: attr(attrs, :spoken_text),
        delivery: attr(attrs, :delivery),
        gap_ms: attr(attrs, :gap_ms) || 0
      })
      |> Ecto.Changeset.validate_inclusion(:kind, @kinds)

    case Repo.insert(changeset) do
      {:ok, _} -> char_ids
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp ensure_character(episode, name, char_ids) do
    if Map.has_key?(char_ids, String.downcase(name)),
      do: char_ids,
      else: insert_character(episode, %{name: name}, char_ids)
  end

  ## Characters

  def get_character!(id), do: Repo.get!(Character, id)

  def update_character(%Character{} = character, attrs) do
    attrs = attrs |> stringify() |> Map.drop(["id", "episode_id"])

    character
    |> Character.changeset(attrs)
    |> Ecto.Changeset.validate_required([:name])
    |> Repo.update()
  end

  @doc "Set (or clear with nil) the Studio voice id of a character."
  def set_character_voice(%Character{} = character, voice_id),
    do: update_character(character, %{voice_id: blank_to_nil(voice_id)})

  ## Lines

  def get_line!(id), do: Line |> Repo.get!(id) |> Repo.preload([:character, :clip])

  @doc """
  Update a line. Changing its spoken text, character, delivery note or kind deletes its recording
  (row and file). A `character_id` must belong to the same episode.
  """
  def update_line(%Line{} = line, attrs) do
    attrs = attrs |> stringify() |> Map.drop(["id", "episode_id", "position"])

    changeset =
      line
      |> Line.changeset(attrs)
      |> Ecto.Changeset.validate_inclusion(:kind, @kinds)
      |> validate_exists(:clip_id, Promptly.Library.Clip)
      |> validate_character(line)

    result =
      Repo.transaction(fn ->
        case Repo.update(changeset) do
          {:ok, updated} ->
            files =
              if Enum.any?(@invalidating, &Map.has_key?(changeset.changes, &1)),
                do: delete_recording(updated.id),
                else: []

            {updated, files}

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    with {:ok, {updated, files}} <- result do
      remove_files("recordings", files)
      {:ok, Repo.preload(updated, [:character, :clip], force: true)}
    end
  end

  # ecto_sqlite3 cannot map foreign key errors to changeset errors, so check existence ourselves.
  defp validate_exists(changeset, field, schema) do
    Ecto.Changeset.validate_change(changeset, field, fn _, id ->
      if is_nil(id) or Repo.exists?(from r in schema, where: r.id == ^id),
        do: [],
        else: [{field, "does not exist"}]
    end)
  end

  defp validate_character(changeset, line) do
    Ecto.Changeset.validate_change(changeset, :character_id, fn :character_id, id ->
      if is_nil(id) or
           Repo.exists?(
             from c in Character, where: c.id == ^id and c.episode_id == ^line.episode_id
           ),
         do: [],
         else: [character_id: "does not belong to this episode"]
    end)
  end

  @doc """
  Insert a new line after `position` (0 = at the top), shifting later lines down.
  Defaults: kind "speech", gap 300 ms.
  """
  def add_line(%Episode{} = episode, after_position, attrs \\ %{})
      when is_integer(after_position) do
    attrs =
      attrs
      |> stringify()
      |> Map.drop(["id"])
      |> Map.merge(%{"episode_id" => episode.id, "position" => after_position + 1})
      |> Map.put_new("kind", "speech")
      |> Map.put_new("gap_ms", 300)

    changeset =
      %Line{}
      |> Line.changeset(attrs)
      |> Ecto.Changeset.validate_inclusion(:kind, @kinds)
      |> validate_character(%Line{episode_id: episode.id})

    result =
      Repo.transaction(fn ->
        from(l in Line, where: l.episode_id == ^episode.id and l.position > ^after_position)
        |> Repo.update_all(inc: [position: 1])

        case Repo.insert(changeset) do
          {:ok, line} -> line
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    with {:ok, line} <- result, do: {:ok, Repo.preload(line, [:character, :clip])}
  end

  @doc "Delete a line and its recording (row and file); later positions close up."
  def delete_line(%Line{} = line) do
    result =
      Repo.transaction(fn ->
        files = delete_recording(line.id)

        case Repo.delete(line) do
          {:ok, deleted} ->
            from(l in Line,
              where: l.episode_id == ^line.episode_id and l.position > ^line.position
            )
            |> Repo.update_all(inc: [position: -1])

            {deleted, files}

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    with {:ok, {deleted, files}} <- result do
      remove_files("recordings", files)
      {:ok, deleted}
    end
  end

  @doc "Swap a line with its neighbour. At either end this is a no-op."
  def move_line(%Line{} = line, direction) when direction in [:up, :down] do
    Repo.transaction(fn ->
      current = Repo.get!(Line, line.id)
      target = if direction == :up, do: current.position - 1, else: current.position + 1

      neighbour =
        Repo.one(
          from l in Line, where: l.episode_id == ^current.episode_id and l.position == ^target
        )

      if neighbour do
        Repo.update!(Ecto.Changeset.change(neighbour, position: current.position))
        Repo.update!(Ecto.Changeset.change(current, position: target))
      end

      Repo.get!(Line, line.id) |> Repo.preload([:character, :clip])
    end)
  end

  @doc """
  Assign a clip to a cue line, or `:drop` it, and remember the choice (for the episode's show and
  shared) through `Promptly.Library.remember_cue/3`. `nil` only clears the line's clip.
  """
  def set_cue_clip(%Line{kind: "cue"} = line, choice)
      when is_integer(choice) or choice in [:drop, nil] do
    clip_id = if is_integer(choice), do: choice, else: nil

    changeset =
      line
      |> Line.changeset(%{clip_id: clip_id})
      |> validate_exists(:clip_id, Promptly.Library.Clip)

    Repo.transaction(fn ->
      updated =
        case Repo.update(changeset) do
          {:ok, updated} -> updated
          {:error, changeset} -> Repo.rollback(changeset)
        end

      if choice != nil do
        show_id = Repo.one(from e in Episode, where: e.id == ^line.episode_id, select: e.show_id)
        name = line.cue_name || Library.normalize_cue(line.source_text)

        for scope <- Enum.uniq([show_id, nil]) do
          case Library.remember_cue(name, scope, choice) do
            {:ok, _} -> :ok
            {:error, changeset} -> Repo.rollback(changeset)
          end
        end
      end

      Repo.preload(updated, [:character, :clip], force: true)
    end)
  end

  def set_cue_clip(%Line{} = line, _choice) do
    {:error, line |> Ecto.Changeset.change() |> Ecto.Changeset.add_error(:kind, "is not a cue")}
  end

  ## Recording / file helpers

  # Deletes the recording row; returns the file names to remove once the transaction commits.
  defp delete_recording(line_id) do
    recordings = Repo.all(from r in Recording, where: r.line_id == ^line_id)
    Enum.each(recordings, &Repo.delete!/1)
    Enum.map(recordings, & &1.file)
  end

  defp remove_files(dir, files) do
    root = Path.expand(Paths.data_dir())

    for file <- files, is_binary(file), file != "" do
      path =
        if Path.type(file) == :absolute,
          do: Path.expand(file),
          else: Path.expand(Paths.join(dir, file))

      if String.starts_with?(path, root <> "/"), do: File.rm(path)
    end

    :ok
  end

  ## Small helpers

  defp attr(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, to_string(key)))

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp blank_to_nil(v) when v in [nil, ""], do: nil
  defp blank_to_nil(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp blank_to_nil(v), do: v

  defp to_id(v) when is_binary(v) do
    case Integer.parse(v) do
      {i, ""} -> i
      _ -> nil
    end
  end

  defp to_id(v), do: v

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(v), do: to_string(v)
end
