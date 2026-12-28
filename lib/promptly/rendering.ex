defmodule Promptly.Rendering do
  @moduledoc """
  Recording, stitching and versions.

  * `start_render/1` enqueues a job that records every speech line without a current
    recording (resuming where it stopped), stitches, and creates a version.
  * `start_redo/1` re-records one line with a fresh seed and re-stitches.

  Progress is broadcast on `Promptly.PubSub`, topic `"episode:<id>"`, as
  `{:render_progress, %{done: n, total: m, line_id: id | nil, stage: stage, message: text}}`
  with `stage` one of `:recording | :stitching | :done | :error`.

  Files: recordings in `Promptly.Paths.dir("recordings")`, versions (MP3 and cover) in
  `Promptly.Paths.dir("versions")`. Database columns hold file names relative to those
  directories; use `recording_path/1` and `version_path/2`.
  """
  import Ecto.Query

  alias Promptly.{Paths, Repo, Settings}
  alias Promptly.Episodes.{AiResponse, Character, Episode, Line}

  alias Promptly.Rendering.{
    Cover,
    FFmpeg,
    Pronunciation,
    Recorder,
    Recording,
    Stitcher,
    Version,
    Worker
  }

  @type stage :: :recording | :stitching | :done | :error | :idle | :queued

  # --- jobs ---------------------------------------------------------------

  @doc """
  Enqueue a render. If a job for this episode is already waiting or running, Oban returns
  that job with `conflict?: true` and nothing new is queued.
  """
  @spec start_render(integer()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def start_render(episode_id) do
    %{episode_id: episode_id} |> Worker.new() |> Oban.insert()
  end

  @doc "Enqueue a redo of one line (fresh seed), then a re-stitch into a new version."
  @spec start_redo(integer()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def start_redo(line_id) do
    case Repo.get(Line, line_id) do
      nil -> {:error, :not_found}
      line -> %{episode_id: line.episode_id, line_id: line.id} |> Worker.new() |> Oban.insert()
    end
  end

  # --- progress -----------------------------------------------------------

  def topic(episode_id), do: "episode:#{episode_id}"

  def subscribe(episode_id), do: Phoenix.PubSub.subscribe(Promptly.PubSub, topic(episode_id))

  @doc """
  Last known progress for the episode (for a page that just opened). Uses the last broadcast
  if there is one, otherwise derives it from the database.
  """
  @spec progress(integer()) :: %{
          done: integer(),
          total: integer(),
          line_id: integer() | nil,
          stage: stage(),
          message: String.t()
        }
  def progress(episode_id) do
    case :persistent_term.get({__MODULE__, :progress, episode_id}, nil) do
      nil ->
        derived_progress(episode_id)

      %{stage: stage} = last when stage in [:recording, :stitching] ->
        # A crashed job must not leave the page "busy" forever.
        if job_active?(episode_id), do: last, else: derived_progress(episode_id)

      last ->
        last
    end
  end

  defp job_active?(episode_id) do
    Repo.exists?(
      from j in Oban.Job,
        where:
          j.worker == "Promptly.Rendering.Worker" and
            j.state in ["available", "scheduled", "executing", "retryable"] and
            fragment("json_extract(?, '$.episode_id')", j.args) == ^episode_id
    )
  end

  defp derived_progress(episode_id) do
    lines = speech_lines(episode_id)

    recorded =
      Repo.all(
        from r in Recording, where: r.line_id in ^Enum.map(lines, & &1.id), select: r.line_id
      )

    done = length(lines) - length(Enum.reject(lines, &(&1.id in recorded)))
    has_version = Repo.exists?(from v in Version, where: v.episode_id == ^episode_id)

    {stage, message} =
      cond do
        has_version and done == length(lines) -> {:done, "Rendered."}
        true -> {:idle, "Not rendered yet."}
      end

    %{done: done, total: length(lines), line_id: nil, stage: stage, message: message}
  end

  defp emit(episode_id, stage, done, total, line_id, message) do
    payload = %{done: done, total: total, line_id: line_id, stage: stage, message: message}
    :persistent_term.put({__MODULE__, :progress, episode_id}, payload)
    Phoenix.PubSub.broadcast(Promptly.PubSub, topic(episode_id), {:render_progress, payload})
  end

  defp speech_lines(episode_id) do
    Repo.all(
      from l in Line,
        where: l.episode_id == ^episode_id and l.kind == "speech" and not is_nil(l.spoken_text),
        order_by: l.position
    )
    |> Enum.filter(&(String.trim(&1.spoken_text) != ""))
  end

  # --- the render run (called by the worker) ------------------------------

  @doc """
  Run a render in the calling process. `line_id` set means redo of that one line.
  Returns `{:ok, version}` or `{:error, readable_message}`; broadcasts progress either way.
  """
  @spec render(integer(), integer() | nil) :: {:ok, Version.t()} | {:error, String.t()}
  def render(episode_id, line_id \\ nil) do
    state = %{total: 0, done: 0, line_id: line_id}

    try do
      case do_render(episode_id, line_id, state) do
        {:ok, version} ->
          {:ok, version}

        {:error, message, st} ->
          emit(episode_id, :error, st.done, st.total, st.line_id, message)
          {:error, message}
      end
    rescue
      e ->
        message = "Rendering stopped unexpectedly: " <> Exception.message(e)
        emit(episode_id, :error, 0, 0, line_id, message)
        {:error, message}
    end
  end

  defp do_render(episode_id, redo_line_id, state) do
    episode = Episode |> Repo.get(episode_id) |> Repo.preload(:show)

    if is_nil(episode) do
      {:error, "Episode not found.", state}
    else
      settings = Settings.get()
      lines = load_lines(episode_id)
      entries = Pronunciation.entries_for(episode.show_id)
      recordings = load_recordings(lines)

      with {:ok, recordings, state} <-
             record_lines(episode, lines, recordings, settings, entries, redo_line_id, state),
           {:ok, version} <- stitch(episode, lines, recordings, settings, state) do
        {:ok, version}
      end
    end
  end

  defp load_lines(episode_id) do
    Repo.all(
      from l in Line,
        where: l.episode_id == ^episode_id,
        order_by: [asc: l.position, asc: l.id],
        preload: [:character]
    )
  end

  defp load_recordings(lines) do
    ids = Enum.map(lines, & &1.id)
    Repo.all(from r in Recording, where: r.line_id in ^ids) |> Map.new(&{&1.line_id, &1})
  end

  defp record_lines(episode, lines, recordings, settings, entries, redo_line_id, state) do
    speech =
      Enum.filter(lines, &(&1.kind == "speech" and String.trim(&1.spoken_text || "") != ""))

    {pending, state} =
      case redo_line_id do
        nil ->
          pending = Enum.reject(speech, &Recorder.current?(&1, &1.character, recordings[&1.id]))
          {pending, %{state | total: length(speech), done: length(speech) - length(pending)}}

        id ->
          pending = Enum.filter(speech, &(&1.id == id))
          {pending, %{state | total: length(pending), done: 0}}
      end

    if redo_line_id && pending == [] do
      {:error, "That line is not a speech line, so there is nothing to re-record.", state}
    else
      Enum.reduce_while(pending, {:ok, recordings, state}, fn line, {:ok, recs, st} ->
        st = %{st | line_id: line.id}

        emit(
          episode.id,
          :recording,
          st.done,
          st.total,
          line.id,
          "Recording line #{line.position} (#{st.done + 1} of #{st.total})"
        )

        existing = recs[line.id]
        opts = [settings: settings, entries: entries, existing: existing]

        opts =
          if redo_line_id,
            do: [{:seed, Recorder.fresh_seed(existing && existing.seed)} | opts],
            else: opts

        case Recorder.record(line, line.character, opts) do
          {:ok, rec} ->
            st = %{st | done: st.done + 1}

            emit(
              episode.id,
              :recording,
              st.done,
              st.total,
              line.id,
              "Recorded line #{line.position}"
            )

            {:cont, {:ok, Map.put(recs, line.id, rec), st}}

          {:error, {:out_of_memory, detail}} ->
            {:halt,
             {:error,
              "The voice server ran out of GPU memory (#{String.slice(detail, 0, 200)}). " <>
                "Finished lines are kept. Free some memory and press Generate again to continue.",
              st}}

          {:error, {:failed, message}} ->
            {:halt, {:error, message, st}}
        end
      end)
    end
  end

  defp stitch(episode, lines, recordings, settings, state) do
    emit(episode.id, :stitching, state.total, state.total, state.line_id, "Stitching the episode")
    fail = fn message -> {:error, message, state} end

    with {:ok, items} <- Stitcher.build_items(episode, lines, recordings) |> tag(fail),
         placed = Stitcher.timeline(items),
         number = next_number(episode.id),
         stamp = unique(),
         mp3_name = "ep#{episode.id}-v#{number}-#{stamp}.mp3",
         cover_name = "ep#{episode.id}-v#{number}-#{stamp}.jpg",
         mp3_path = Paths.join("versions", mp3_name),
         cover_path = Paths.join("versions", cover_name),
         {:ok, _} <- Cover.generate(episode, cover_path) |> tag(fail),
         {:ok, _} <-
           Stitcher.render(placed, cover_path, metadata(episode, settings), mp3_path)
           |> tag(fail, [cover_path]),
         {:ok, duration} <- FFmpeg.duration_ms(mp3_path) |> tag(fail, [cover_path, mp3_path]) do
      snapshot = snapshot(episode, lines, recordings, placed)

      attrs = %{
        number: number,
        mp3_file: mp3_name,
        cover_file: cover_name,
        duration_ms: duration,
        size_bytes: File.stat!(mp3_path).size,
        snapshot: snapshot,
        episode_id: episode.id
      }

      case Repo.transaction(fn ->
             version = %Version{} |> Version.changeset(attrs) |> Repo.insert!()
             episode |> Episode.changeset(%{status: "rendered"}) |> Repo.update!()
             version
           end) do
        {:ok, version} ->
          emit(
            episode.id,
            :done,
            state.total,
            state.total,
            state.line_id,
            "Version #{number} is ready"
          )

          {:ok, version}

        {:error, reason} ->
          File.rm(mp3_path)
          File.rm(cover_path)
          fail.("Could not save the version: #{inspect(reason)}")
      end
    end
  end

  defp tag(result, fail, cleanup \\ [])
  defp tag({:ok, _} = ok, _fail, _cleanup), do: ok

  defp tag({:error, message}, fail, cleanup) do
    Enum.each(cleanup, &File.rm/1)
    fail.(message)
  end

  defp next_number(episode_id) do
    (Repo.one(from v in Version, where: v.episode_id == ^episode_id, select: max(v.number)) || 0) +
      1
  end

  defp metadata(episode, settings) do
    album =
      case episode.show do
        nil -> settings.oneoffs_title
        show -> show.name
      end

    # Title and artist follow the episode's own values, then the show, then the system defaults.
    meta = Promptly.Episodes.Metadata.values(episode)

    %{
      title: meta.title,
      album: album,
      artist: meta.author,
      track: episode.number && Integer.to_string(episode.number),
      comment: episode.show_notes
    }
  end

  defp snapshot(episode, lines, recordings, placed) do
    starts = Map.new(placed, &{Map.get(&1, :line_id), &1.start_ms})
    characters = Repo.all(from c in Character, where: c.episode_id == ^episode.id, order_by: c.id)
    ai = Repo.all(from a in AiResponse, where: a.episode_id == ^episode.id, order_by: a.id)

    %{
      "episode" => %{
        "id" => episode.id,
        "number" => episode.number,
        "title" => episode.title,
        "summary" => episode.summary,
        "show_notes" => episode.show_notes,
        "show_id" => episode.show_id,
        "show_name" => episode.show && episode.show.name
      },
      "script" => episode.source_script,
      "ai_responses" =>
        Enum.map(ai, fn a ->
          %{
            "id" => a.id,
            "model" => a.model,
            "request" => a.request,
            "raw_response" => a.raw_response,
            "parsed" => a.parsed,
            "created_at" => a.inserted_at && DateTime.to_iso8601(a.inserted_at)
          }
        end),
      "lines" =>
        Enum.map(lines, fn l ->
          rec = recordings[l.id]

          %{
            "id" => l.id,
            "position" => l.position,
            "kind" => l.kind,
            "cue_name" => l.cue_name,
            "character_id" => l.character_id,
            "character" => l.character && l.character.name,
            "source_text" => l.source_text,
            "spoken_text" => l.spoken_text,
            "delivery" => l.delivery,
            "gap_ms" => l.gap_ms,
            "clip_id" => l.clip_id,
            "start_ms" => starts[l.id],
            "recording" =>
              rec &&
                %{
                  "text" => rec.text,
                  "voice_id" => rec.voice_id,
                  "delivery" => rec.delivery,
                  "seed" => rec.seed,
                  "duration_ms" => rec.duration_ms
                }
          }
        end),
      "characters" =>
        Enum.map(characters, fn c ->
          %{
            "id" => c.id,
            "name" => c.name,
            "description" => c.description,
            "personality" => c.personality,
            "voice_description" => c.voice_description,
            "voice_age" => c.voice_age,
            "voice_pitch" => c.voice_pitch,
            "voice_tone" => c.voice_tone,
            "voice_pace" => c.voice_pace,
            "voice_id" => c.voice_id
          }
        end),
      "pronunciations" =>
        episode.show_id
        |> Pronunciation.list_for()
        |> Enum.map(
          &%{"term" => &1.term, "spoken" => &1.spoken, "scope" => Atom.to_string(&1.scope)}
        )
    }
    |> Jason.encode!()
    |> Jason.decode!()
  end

  # --- versions -----------------------------------------------------------

  @spec list_versions(integer()) :: [Version.t()]
  def list_versions(episode_id) do
    Repo.all(from v in Version, where: v.episode_id == ^episode_id, order_by: [desc: v.number])
  end

  @spec get_version!(integer()) :: Version.t()
  def get_version!(id), do: Repo.get!(Version, id)

  @doc "Delete a version and its files. A published version cannot be deleted."
  @spec delete_version(Version.t() | integer()) :: {:ok, Version.t()} | {:error, :published}
  def delete_version(%Version{} = version) do
    if Repo.exists?(from p in "publications", where: p.version_id == ^version.id) do
      {:error, :published}
    else
      {:ok, _} = Repo.delete(version)
      File.rm(version_path(version, :mp3))
      File.rm(version_path(version, :cover))
      {:ok, version}
    end
  end

  def delete_version(id) when is_integer(id), do: id |> get_version!() |> delete_version()

  @doc "Absolute path of a version file."
  @spec version_path(Version.t(), :mp3 | :cover) :: Path.t()
  def version_path(%Version{} = v, :mp3), do: Paths.join("versions", v.mp3_file)
  def version_path(%Version{} = v, :cover), do: Paths.join("versions", v.cover_file)

  @doc "Absolute path of a recording's WAV."
  @spec recording_path(Recording.t()) :: Path.t()
  def recording_path(%Recording{} = r), do: Paths.join("recordings", r.file)

  @doc "The current recording of a line, or nil."
  def get_recording(line_id), do: Repo.get_by(Recording, line_id: line_id)

  defp unique, do: :crypto.strong_rand_bytes(4) |> Base.url_encode64(padding: false)
end
