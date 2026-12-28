defmodule PromptlyWeb.RenderComponents do
  @moduledoc """
  Small pieces shared by the Render and Publish pages: the step links, the progress bar and
  formatting helpers for durations, sizes and times.
  """
  use PromptlyWeb, :html

  @doc "Back/forward links between the review, render and publish pages."
  attr :episode_id, :integer, required: true
  attr :current, :atom, values: [:render, :publish], required: true

  def episode_steps(assigns) do
    ~H"""
    <nav id="episode-steps" aria-label="Episode steps" class="flex flex-wrap gap-2 text-sm">
      <.link id="steps-details" navigate={~p"/episodes/#{@episode_id}"} class="btn btn-ghost btn-sm">
        <.icon name="hero-adjustments-horizontal" class="size-4" /> Details
      </.link>
      <.link
        id="steps-review"
        navigate={~p"/episodes/#{@episode_id}/review"}
        class="btn btn-ghost btn-sm"
      >
        <.icon name="hero-pencil-square" class="size-4" /> Review lines
      </.link>
      <.link
        id="steps-render"
        navigate={~p"/episodes/#{@episode_id}/render"}
        aria-current={if @current == :render, do: "page"}
        class={["btn btn-sm", if(@current == :render, do: "btn-primary btn-soft", else: "btn-ghost")]}
      >
        <.icon name="hero-microphone" class="size-4" /> Generate and listen
      </.link>
      <.link
        id="steps-publish"
        navigate={~p"/episodes/#{@episode_id}/publish"}
        aria-current={if @current == :publish, do: "page"}
        class={["btn btn-sm", if(@current == :publish, do: "btn-primary btn-soft", else: "btn-ghost")]}
      >
        <.icon name="hero-globe-alt" class="size-4" /> Publish
      </.link>
    </nav>
    """
  end

  @doc "Progress panel for a render: bar, stage and the current message."
  attr :progress, :map, required: true

  def progress_panel(assigns) do
    assigns = assign(assigns, :percent, percent(assigns.progress))

    ~H"""
    <div id="render-progress" class="space-y-2" data-stage={@progress.stage}>
      <div class="flex items-center justify-between gap-2 text-sm">
        <span id="render-stage" class="font-medium">{stage_label(@progress.stage)}</span>
        <span id="render-count" class="tabular-nums opacity-70">
          {@progress.done} of {@progress.total} lines
        </span>
      </div>
      <progress
        id="render-bar"
        class={[
          "progress w-full",
          @progress.stage == :error && "progress-error",
          @progress.stage == :done && "progress-success",
          @progress.stage not in [:error, :done] && "progress-primary"
        ]}
        value={@percent}
        max="100"
      ></progress>
      <p id="render-message" class={["text-sm", @progress.stage == :error && "text-error"]}>
        {@progress.message}
      </p>
    </div>
    """
  end

  def percent(%{total: total, done: done}) when is_integer(total) and total > 0,
    do: min(100, round(done * 100 / total))

  def percent(%{stage: :done}), do: 100
  def percent(_), do: 0

  def stage_label(:idle), do: "Ready"
  def stage_label(:queued), do: "Waiting to start"
  def stage_label(:recording), do: "Recording lines"
  def stage_label(:stitching), do: "Stitching the episode"
  def stage_label(:done), do: "Finished"
  def stage_label(:error), do: "Stopped"
  def stage_label(_), do: "Ready"

  @doc "Milliseconds as m:ss (or h:mm:ss)."
  def format_duration(nil), do: "unknown"

  def format_duration(ms) when is_integer(ms) do
    total = div(ms + 500, 1000)
    h = div(total, 3600)
    m = div(rem(total, 3600), 60)
    s = rem(total, 60)

    if h > 0,
      do: "#{h}:#{pad(m)}:#{pad(s)}",
      else: "#{m}:#{pad(s)}"
  end

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  @doc "Bytes as KB or MB."
  def format_size(nil), do: "unknown"
  def format_size(bytes) when bytes < 1024, do: "#{bytes} B"
  def format_size(bytes) when bytes < 1024 * 1024, do: "#{Float.round(bytes / 1024, 1)} KB"
  def format_size(bytes), do: "#{Float.round(bytes / 1024 / 1024, 1)} MB"

  def format_time(nil), do: ""
  def format_time(dt), do: Calendar.strftime(dt, "%Y-%m-%d %H:%M UTC")
end
