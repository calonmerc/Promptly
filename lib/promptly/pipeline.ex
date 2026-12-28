defmodule Promptly.Pipeline do
  @moduledoc """
  Runs an episode through the whole flow without the UI: analyze, cast from remembered voices,
  review, render and (only if asked) publish.

  It stops, with `pipeline: "waiting"` and a plain note, as soon as a human is needed:

    * a character has no remembered voice (or the remembered voice no longer exists in the Studio)
    * a cue has no clip and `drop_unmatched_cues` is off

  Fix it in the UI (or by assigning voices) and call `continue/1`. Every step is skipped if the
  episode is already past it, so `continue/1` resumes where it stopped.

  `pipeline` is `nil` for episodes driven by hand, then `"running"`, `"waiting"`, `"failed"` or
  `"done"`.
  """
  import Ecto.Query

  alias Promptly.{Analysis, Episodes, Library, Publishing, Rendering, Repo, Settings, Voices}
  alias Promptly.Episodes.Episode
  alias Promptly.Pipeline.Worker

  @doc """
  Create an episode from a script and start the pipeline in the background.

  Attrs: `:script` (required), `:show_id` (nil for a one-off), `:auto_render` (default true),
  `:auto_publish` (default false; implies rendering), `:drop_unmatched_cues` (default false).

  Returns `{:ok, episode}` right away (status "draft", pipeline "running").
  """
  @spec submit(map()) ::
          {:ok, Episode.t()} | {:error, Ecto.Changeset.t() | {:invalid, String.t()}}
  def submit(attrs) do
    auto_publish = truthy(attrs[:auto_publish], false)
    auto_render = auto_publish or truthy(attrs[:auto_render], true)

    with :ok <- check_publish_allowed(auto_publish, attrs[:show_id]),
         {:ok, episode} <-
           Episodes.create_episode(%{script: attrs[:script], show_id: attrs[:show_id]}),
         {:ok, episode} <-
           Episodes.update_episode(episode, %{
             pipeline: "running",
             pipeline_note: "Queued.",
             auto_render: auto_render,
             auto_publish: auto_publish,
             drop_unmatched_cues: truthy(attrs[:drop_unmatched_cues], false)
           }) do
      enqueue(episode.id)
      {:ok, episode}
    end
  end

  @doc "Resume a waiting or failed pipeline (or start one for a hand-driven episode)."
  @spec continue(integer(), keyword()) ::
          {:ok, Episode.t()} | {:error, :not_found | :already_running}
  def continue(episode_id, opts \\ []) do
    case Episodes.get_episode(episode_id) do
      nil ->
        {:error, :not_found}

      %Episode{pipeline: "running"} = ep ->
        if active_job?(ep.id), do: {:error, :already_running}, else: restart(ep, opts)

      ep ->
        restart(ep, opts)
    end
  end

  @doc """
  Replace an episode's script and analyze the new one in the background. Everything is replaced
  at once only if the analysis succeeds (see `reanalyze/2`); the pipeline then carries on as for
  a new episode, using the episode's own `auto_render`/`auto_publish`/`drop_unmatched_cues`
  (or the ones given in `opts`).

  Errors: `:not_found`, `:already_running`, `{:invalid, message}` (blank script).
  """
  @spec replace_script(integer(), String.t(), keyword()) ::
          {:ok, Episode.t()} | {:error, :not_found | :already_running | {:invalid, String.t()}}
  def replace_script(episode_id, script, opts \\ []) when is_binary(script) do
    cond do
      String.trim(script) == "" ->
        {:error, {:invalid, "The script is empty."}}

      is_nil(Repo.get(Episode, episode_id)) ->
        {:error, :not_found}

      busy?(episode_id) ->
        {:error, :already_running}

      true ->
        attrs =
          %{pipeline: "running", pipeline_note: "Queued."}
          |> maybe_put(:auto_render, opts[:auto_render])
          |> maybe_put(:auto_publish, opts[:auto_publish])
          |> maybe_put(:drop_unmatched_cues, opts[:drop_unmatched_cues])

        attrs = if attrs[:auto_publish], do: Map.put(attrs, :auto_render, true), else: attrs
        ep = Episodes.get_episode!(episode_id)

        with :ok <- check_publish_allowed(attrs[:auto_publish] || false, ep.show_id),
             {:ok, ep} <- Episodes.update_episode(ep, attrs) do
          %{episode_id: ep.id, script: script} |> Worker.new() |> Oban.insert()
          {:ok, ep}
        end
    end
  end

  @doc """
  Analyze `script` and, if that works, replace the episode's script, characters and lines with
  the result in one step. A failed analysis changes nothing.

  Lines (and their recordings) are replaced. Characters with the same name keep their voice, and
  those a person edited keep everything they edited. Versions and publications are not touched.
  The title, summary, show notes and warnings come from the new analysis, the status becomes
  "analyzed" and the pipeline state is cleared.
  """
  @spec reanalyze(Episode.t(), String.t()) :: {:ok, Episode.t()} | {:error, term()}
  def reanalyze(%Episode{} = episode, script) do
    episode = Episodes.reload(episode)

    with {:ok, result} <-
           Analysis.analyze_and_describe(script, locked: Episodes.locked_voices(episode)),
         {:ok, episode} <-
           Episodes.save_analysis(episode, result, result.responses, script: script) do
      Episodes.update_episode(episode, %{pipeline: nil, pipeline_note: nil})
    end
  end

  @doc "True while a pipeline or render job is waiting or running for the episode."
  @spec busy?(integer()) :: boolean()
  def busy?(episode_id), do: active_job?(episode_id)

  @doc "Run a script replacement. Called by `Promptly.Pipeline.Worker`."
  @spec run_replace(integer(), String.t()) :: :ok
  def run_replace(episode_id, script) do
    case Episodes.get_episode(episode_id) do
      nil ->
        :ok

      episode ->
        set(episode_id, "running", "Analyzing the new script…")

        case reanalyze(episode, script) do
          {:ok, episode} ->
            episode |> advance() |> finish(episode_id)

          {:error, reason} ->
            fail(
              episode_id,
              "Analysis of the new script failed: #{describe(reason)}. The previous script and analysis are unchanged."
            )
        end
    end
  rescue
    e -> fail(episode_id, "Unexpected error: " <> Exception.message(e))
  end

  defp restart(ep, opts) do
    attrs =
      %{pipeline: "running", pipeline_note: "Queued."}
      |> maybe_put(:auto_render, opts[:auto_render])
      |> maybe_put(:auto_publish, opts[:auto_publish])
      |> maybe_put(:drop_unmatched_cues, opts[:drop_unmatched_cues])

    attrs = if attrs[:auto_publish], do: Map.put(attrs, :auto_render, true), else: attrs

    with :ok <- check_publish_allowed(attrs[:auto_publish] || false, ep.show_id),
         {:ok, ep} <- Episodes.update_episode(ep, attrs) do
      enqueue(ep.id)
      {:ok, ep}
    end
  end

  defp enqueue(episode_id) do
    %{episode_id: episode_id} |> Worker.new() |> Oban.insert()
  end

  defp active_job?(episode_id) do
    Repo.exists?(
      from j in Oban.Job,
        where:
          j.worker in ["Promptly.Pipeline.Worker", "Promptly.Rendering.Worker"] and
            j.state in ["available", "scheduled", "executing", "retryable"] and
            fragment("json_extract(?, '$.episode_id')", j.args) == ^episode_id
    )
  end

  ## Running

  @doc "Run the steps for one episode. Called by `Promptly.Pipeline.Worker`."
  @spec run(integer()) :: :ok
  def run(episode_id) do
    case Episodes.get_episode(episode_id) do
      nil -> :ok
      episode -> episode |> advance() |> finish(episode_id)
    end
  rescue
    e -> fail(episode_id, "Unexpected error: " <> Exception.message(e))
  end

  defp finish(:ok, _id), do: :ok
  defp finish({:done, note}, id), do: set(id, "done", note)
  defp finish({:waiting, note}, id), do: set(id, "waiting", note)
  defp finish({:failed, note}, id), do: set(id, "failed", note)

  defp fail(id, note) do
    set(id, "failed", note)
    :ok
  end

  defp advance(%Episode{status: "draft"} = ep) do
    set(ep.id, "running", "Analyzing the script…")

    case Analysis.analyze_and_describe(ep.source_script) do
      {:ok, result} ->
        case Episodes.save_analysis(ep, result, result.responses) do
          {:ok, ep} -> advance(ep)
          {:error, reason} -> {:failed, "Could not save the analysis: #{inspect(reason)}"}
        end

      {:error, :ai_not_configured} ->
        {:failed, "The AI endpoint is not configured. Set it in Settings."}

      {:error, reason} ->
        {:failed, "Analysis failed: #{describe(reason)}"}
    end
  end

  defp advance(%Episode{status: "analyzed"} = ep) do
    set(ep.id, "running", "Casting characters from remembered voices…")
    ep = Episodes.reload(ep)

    case cast(ep) do
      :ok ->
        {:ok, ep} = Episodes.update_episode(ep, %{status: "cast"})
        advance(ep)

      {:missing, names} ->
        {:waiting,
         "No saved voice for: #{Enum.join(names, ", ")}. Cast them (or assign voices) and continue."}

      {:error, msg} ->
        {:failed, msg}
    end
  end

  defp advance(%Episode{status: "cast"} = ep) do
    set(ep.id, "running", "Checking cues…")
    ep = Episodes.reload(ep)
    Library.auto_assign_cues(ep)

    unmatched = Library.unmatched_cues(ep)

    cond do
      unmatched == [] ->
        mark_reviewed(ep)

      ep.drop_unmatched_cues ->
        Enum.each(unmatched, &Episodes.set_cue_clip(&1, :drop))
        mark_reviewed(ep)

      true ->
        names = unmatched |> Enum.map(&(&1.cue_name || &1.source_text)) |> Enum.uniq()

        {:waiting,
         "No clip for cue(s): #{Enum.join(names, ", ")}. Upload a clip, assign or drop them, and continue."}
    end
  end

  defp advance(%Episode{status: "reviewed", auto_render: true} = ep) do
    set(ep.id, "running", "Rendering…")

    case Rendering.start_render(ep.id) do
      {:ok, _job} -> :ok
      {:error, reason} -> {:failed, "Could not start rendering: #{inspect(reason)}"}
    end
  end

  defp advance(%Episode{status: "reviewed"}), do: {:done, "Reviewed. Ready to render."}
  defp advance(%Episode{status: "rendered"}), do: {:done, "Rendered."}

  defp mark_reviewed(ep) do
    {:ok, ep} = Episodes.update_episode(ep, %{status: "reviewed"})
    advance(ep)
  end

  # Voices ----------------------------------------------------------------

  defp cast(%Episode{} = ep) do
    speakers =
      ep.lines
      |> Enum.filter(&(&1.kind == "speech" and &1.character_id))
      |> MapSet.new(& &1.character_id)

    characters = Enum.filter(ep.characters, &MapSet.member?(speakers, &1.id))

    case Voices.list_voices() do
      {:error, _} ->
        {:error, "The Studio could not be reached to check voices."}

      {:ok, voices} ->
        known = MapSet.new(voices, & &1.id)

        missing =
          for c <- characters, not assign_voice(c, ep.show_id, known), do: c.name

        if missing == [], do: :ok, else: {:missing, missing}
    end
  end

  # true when the character ends up with a voice that exists in the Studio
  defp assign_voice(character, show_id, known) do
    voice = character.voice_id || Voices.remembered_voice(character.name, show_id)

    cond do
      is_nil(voice) ->
        false

      not MapSet.member?(known, voice) ->
        false

      voice == character.voice_id ->
        true

      true ->
        match?({:ok, _}, Episodes.set_character_voice(character, voice))
    end
  end

  ## After rendering

  @doc """
  Called by the render worker when a render ends (`:ok` or `{:error, message}`). Only acts on
  episodes whose pipeline is still "running", so redoing a line later never republishes.
  """
  @spec render_finished(integer(), :ok | {:error, String.t()}) :: :ok
  def render_finished(episode_id, result) do
    case Repo.get(Episode, episode_id) do
      %Episode{pipeline: "running"} = ep -> after_render(ep, result)
      _ -> :ok
    end
  end

  defp after_render(ep, {:error, message}), do: fail(ep.id, "Rendering failed: #{message}")

  defp after_render(%Episode{auto_publish: true} = ep, :ok) do
    case Rendering.list_versions(ep.id) do
      [version | _] ->
        case Publishing.publish(ep.id, version.id) do
          {:ok, _} -> set(ep.id, "done", "Rendered and published (version #{version.number}).")
          {:error, reason} -> fail(ep.id, "Rendered, but publishing failed: #{describe(reason)}")
        end

      [] ->
        fail(ep.id, "Rendered, but no version was found to publish.")
    end

    :ok
  end

  defp after_render(ep, :ok) do
    set(ep.id, "done", "Rendered.")
    :ok
  end

  ## Helpers

  defp set(episode_id, pipeline, note) do
    from(e in Episode, where: e.id == ^episode_id)
    |> Repo.update_all(set: [pipeline: pipeline, pipeline_note: note])

    :ok
  end

  defp check_publish_allowed(false, _show_id), do: :ok

  defp check_publish_allowed(true, show_id) do
    show = show_id && Promptly.Shows.get_show(show_id)

    cond do
      show && !show.publishable ->
        {:error, {:invalid, "This show is private (not publishable), so it has no feed."}}

      not Settings.s3_configured?(Settings.get()) ->
        {:error,
         {:invalid, "S3 storage is not configured in Settings, so nothing can be published."}}

      true ->
        :ok
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp truthy(nil, default), do: default
  defp truthy(value, _default), do: value in [true, "true", "1", 1]

  defp describe({:invalid_response, msgs}),
    do: "the AI returned an invalid response (#{Enum.join(msgs, "; ")})"

  defp describe(:truncated), do: "the AI's answer was cut off"
  defp describe(:private_show), do: "the show is private"
  defp describe(:s3_not_configured), do: "S3 is not configured"
  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason)
end
