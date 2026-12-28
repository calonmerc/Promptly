defmodule Promptly.Rendering.Worker do
  @moduledoc """
  Oban worker for the `:render` queue. One active job per episode.
  Args: `%{"episode_id" => id}` or `%{"episode_id" => id, "line_id" => id}` for a redo.
  Failures cancel the job with a readable message (no automatic retry);
  finished recordings are kept so a later `Promptly.Rendering.start_render/1` resumes.
  """
  use Oban.Worker,
    queue: :render,
    max_attempts: 1,
    unique: [
      period: :infinity,
      keys: [:episode_id],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"episode_id" => episode_id} = args}) do
    case Promptly.Rendering.render(episode_id, args["line_id"]) do
      {:ok, _version} ->
        Promptly.Pipeline.render_finished(episode_id, :ok)
        :ok

      {:error, message} ->
        Promptly.Pipeline.render_finished(episode_id, {:error, message})
        {:cancel, message}
    end
  end
end
