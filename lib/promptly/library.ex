defmodule Promptly.Library do
  @moduledoc """
  The clip library (intros, outros, sound effects, music) and cue matching.

  A cue line (`"[music]"`) is resolved in this order (`cue_resolution/2`): the line's own clip,
  a remembered choice for the cue (the show's beats the shared one; a choice is a clip or a drop),
  then a clip whose `cues` contain the cue name. Cue names are lowercase.
  """
  import Ecto.Query

  alias Promptly.{Paths, Repo}
  alias Promptly.Episodes.{Episode, Line}
  alias Promptly.Library.{Clip, CueMemory}

  @kinds ~w(intro outro sfx music)

  def kinds, do: @kinds

  ## Cue names

  @doc ~s|Lowercase cue name without surrounding brackets/asterisks: `"[Music]"` -> `"music"`.|
  def normalize_cue(nil), do: nil

  def normalize_cue(text) do
    text
    |> to_string()
    |> String.trim()
    |> String.replace(~r/^[\[\(\*_\s]+|[\]\)\*_\s]+$/u, "")
    |> String.downcase()
  end

  ## Clips

  def list_clips(opts \\ []) do
    query = from c in Clip, order_by: [asc: fragment("lower(?)", c.name), asc: c.id]
    query = if kind = opts[:kind], do: where(query, [c], c.kind == ^kind), else: query
    Repo.all(query)
  end

  def get_clip(id), do: Repo.get(Clip, id)
  def get_clip!(id), do: Repo.get!(Clip, id)

  def change_clip(%Clip{} = clip, attrs \\ %{}), do: clip_changeset(clip, attrs)

  def create_clip(attrs) do
    %Clip{} |> clip_changeset(attrs) |> Repo.insert()
  end

  def update_clip(%Clip{} = clip, attrs) do
    clip |> clip_changeset(Map.drop(stringify(attrs), ["file", "duration_ms"])) |> Repo.update()
  end

  defp clip_changeset(clip, attrs) do
    attrs = stringify(attrs)

    attrs =
      if is_list(attrs["cues"]), do: Map.update!(attrs, "cues", &normalize_cues/1), else: attrs

    clip
    |> Clip.changeset(attrs)
    |> Ecto.Changeset.update_change(:name, &String.trim/1)
    |> Ecto.Changeset.validate_required([:name, :kind, :file])
    |> Ecto.Changeset.validate_inclusion(:kind, @kinds)
    |> Ecto.Changeset.unique_constraint(:name)
  end

  defp normalize_cues(cues) do
    cues |> Enum.map(&normalize_cue/1) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()
  end

  @doc """
  Copy an uploaded audio file into the clips folder. Attrs: `:path`, `:name`, `:kind`
  (and optionally `:cues`; default is the lowercase name). The file is probed with `ffprobe`;
  anything without an audio stream is rejected with an error on `:file`.
  """
  def add_clip_from_upload(attrs) do
    attrs = stringify(attrs)
    path = attrs["path"]
    name = attrs["name"] |> to_string() |> String.trim()
    kind = attrs["kind"]

    base =
      Clip.changeset(%Clip{}, %{name: name, kind: kind})
      |> Ecto.Changeset.validate_required([:name, :kind])
      |> Ecto.Changeset.validate_inclusion(:kind, @kinds)

    with true <- base.valid? || {:invalid, base},
         true <-
           (is_binary(path) and File.regular?(path)) ||
             {:invalid, file_error(base, "file not found")},
         {:ok, duration_ms} <- probe(path) do
      file = "#{Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)}#{safe_ext(path)}"
      dest = Paths.join("clips", file)
      File.cp!(path, dest)

      cues = if is_list(attrs["cues"]), do: attrs["cues"], else: [name]

      case create_clip(%{
             name: name,
             kind: kind,
             file: file,
             duration_ms: duration_ms,
             cues: cues
           }) do
        {:ok, clip} ->
          {:ok, clip}

        {:error, changeset} ->
          File.rm(dest)
          {:error, changeset}
      end
    else
      {:invalid, changeset} -> {:error, %{changeset | action: :insert}}
      {:error, message} -> {:error, %{file_error(base, message) | action: :insert}}
    end
  end

  defp file_error(changeset, message), do: Ecto.Changeset.add_error(changeset, :file, message)

  defp safe_ext(path) do
    ext = path |> Path.extname() |> String.downcase()
    if Regex.match?(~r/^\.[a-z0-9]{1,5}$/, ext), do: ext, else: ".audio"
  end

  defp probe(path) do
    case System.find_executable("ffprobe") do
      nil ->
        {:error, "ffprobe is not installed"}

      exe ->
        args = ~w(-v error -show_entries format=duration:stream=codec_type -of json) ++ [path]

        with {out, 0} <- System.cmd(exe, args, stderr_to_stdout: true),
             {:ok, %{"streams" => streams, "format" => format}} <- Jason.decode(out),
             true <- Enum.any?(streams, &(&1["codec_type"] == "audio")),
             {seconds, _} <- Float.parse(to_string(format["duration"])),
             true <- seconds > 0 do
          {:ok, round(seconds * 1000)}
        else
          _ -> {:error, "is not an audio file"}
        end
    end
  end

  @doc "Delete the clip row and file. Lines, shows and cue memory that pointed at it lose the reference."
  def delete_clip(%Clip{} = clip) do
    result =
      Repo.transaction(fn ->
        Repo.delete_all(from m in CueMemory, where: m.clip_id == ^clip.id)

        case Repo.delete(clip) do
          {:ok, deleted} -> deleted
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    with {:ok, _} <- result, true <- is_binary(clip.file) and clip.file != "" do
      File.rm(Paths.join("clips", Path.basename(clip.file)))
    end

    result
  end

  @doc "The first clip whose cue names include `name` (case-insensitive, brackets ignored)."
  def find_clip_for_cue(name) do
    case normalize_cue(name) do
      nil -> nil
      "" -> nil
      cue -> Enum.find(list_clips(), &(cue in (&1.cues || [])))
    end
  end

  ## Cue memory

  @doc """
  The remembered choice for a cue: `{:clip, clip}`, `:drop` or `nil`. A show's choice beats the
  shared one (`show_id` nil = shared only).
  """
  def remembered_cue(cue_name, show_id) do
    cue = normalize_cue(cue_name)

    scopes = if show_id, do: [show_id, nil], else: [nil]

    Enum.find_value(scopes, fn scope ->
      case find_memory(cue, scope) do
        nil -> nil
        %CueMemory{action: "drop"} -> :drop
        %CueMemory{clip_id: id} when not is_nil(id) -> if clip = get_clip(id), do: {:clip, clip}
        _ -> nil
      end
    end)
  end

  @doc "Remember a cue assignment: a clip id or `:drop`. `show_id` nil = shared."
  def remember_cue(cue_name, show_id, choice) when is_integer(choice) or choice == :drop do
    cue = normalize_cue(cue_name)

    attrs =
      case choice do
        :drop -> %{action: "drop", clip_id: nil}
        id -> %{action: "clip", clip_id: id}
      end

    case find_memory(cue, show_id) do
      nil ->
        %CueMemory{}
        |> CueMemory.changeset(Map.merge(attrs, %{cue_name: cue, show_id: show_id}))
        |> Ecto.Changeset.validate_required([:cue_name, :action])
        |> validate_clip_exists()
        |> Repo.insert()

      memory ->
        memory
        |> CueMemory.changeset(attrs)
        |> validate_clip_exists()
        |> Repo.update()
    end
  end

  # ecto_sqlite3 cannot map foreign key errors to changeset errors, so check existence ourselves.
  defp validate_clip_exists(changeset) do
    Ecto.Changeset.validate_change(changeset, :clip_id, fn _, id ->
      if is_nil(id) or Repo.exists?(from c in Clip, where: c.id == ^id),
        do: [],
        else: [clip_id: "does not exist"]
    end)
  end

  defp find_memory(cue, show_id) do
    query = from m in CueMemory, where: fragment("lower(?)", m.cue_name) == ^cue, limit: 1

    query =
      if show_id,
        do: where(query, [m], m.show_id == ^show_id),
        else: where(query, [m], is_nil(m.show_id))

    Repo.one(query)
  end

  @doc """
  What happens to a cue line: `{:clip, clip}`, `:drop` or `:none`. `show_id` defaults to the
  line's episode's show.
  """
  def cue_resolution(%Line{} = line, show_id \\ :lookup) do
    show_id = if show_id == :lookup, do: episode_show_id(line.episode_id), else: show_id
    name = line.cue_name || normalize_cue(line.source_text)

    own = if line.clip_id, do: get_clip(line.clip_id)

    if own, do: {:clip, own}, else: remembered_or_matched(name, show_id)
  end

  defp remembered_or_matched(name, show_id) do
    case remembered_cue(name, show_id) do
      nil ->
        case find_clip_for_cue(name) do
          nil -> :none
          clip -> {:clip, clip}
        end

      memory ->
        memory
    end
  end

  @doc "Cue lines of the episode that still need a clip or an explicit drop, in script order."
  def unmatched_cues(%Episode{id: id, show_id: show_id}) do
    Repo.all(from l in Line, where: l.episode_id == ^id and l.kind == "cue", order_by: l.position)
    |> Enum.filter(&(cue_resolution(&1, show_id) == :none))
  end

  @doc "Store the matched clip on every unassigned cue line that resolves to one. Returns the count."
  def auto_assign_cues(%Episode{id: id, show_id: show_id}) do
    lines =
      Repo.all(
        from l in Line,
          where: l.episode_id == ^id and l.kind == "cue" and is_nil(l.clip_id),
          order_by: l.position
      )

    Enum.count(lines, fn line ->
      case cue_resolution(line, show_id) do
        {:clip, clip} ->
          line |> Ecto.Changeset.change(clip_id: clip.id) |> Repo.update!()
          true

        _ ->
          false
      end
    end)
  end

  defp episode_show_id(nil), do: nil
  defp episode_show_id(id), do: Repo.one(from e in Episode, where: e.id == ^id, select: e.show_id)

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
