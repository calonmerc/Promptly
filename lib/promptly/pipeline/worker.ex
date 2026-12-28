defmodule Promptly.Pipeline.Worker do
  @moduledoc """
  Oban worker for the `:pipeline` queue: runs `Promptly.Pipeline.run/1` for one episode, or `run_replace/2` when the job carries a new script.
  One active job per episode.
  """
  use Oban.Worker,
    queue: :pipeline,
    max_attempts: 1,
    unique: [
      period: :infinity,
      keys: [:episode_id],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"episode_id" => episode_id, "script" => script}}) do
    Promptly.Pipeline.run_replace(episode_id, script)
    :ok
  end

  def perform(%Oban.Job{args: %{"episode_id" => episode_id}}) do
    Promptly.Pipeline.run(episode_id)
    :ok
  end
end
