defmodule PromptlyWeb.ShowsLive.Index do
  use PromptlyWeb, :live_view

  alias Promptly.{Episodes, Shows}

  @impl true
  def mount(_params, _session, socket) do
    counts =
      Episodes.list_episodes()
      |> Enum.reject(&is_nil(&1.show_id))
      |> Enum.frequencies_by(& &1.show_id)

    {:ok,
     socket
     |> assign(page_title: "Shows", counts: counts)
     |> stream(:shows, Shows.list_shows())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:shows}>
      <.header>
        Shows
        <:subtitle>Episodes can belong to a show or stand alone as one-offs.</:subtitle>
        <:actions>
          <.link navigate={~p"/shows/new"} id="new-show" class="btn btn-primary">
            <.icon name="hero-plus" class="size-5" /> New show
          </.link>
        </:actions>
      </.header>

      <div id="shows" phx-update="stream" class="grid gap-3 sm:grid-cols-2">
        <p id="shows-empty" class="hidden text-sm opacity-70 only:block sm:col-span-2">
          No shows yet. Create one, or make one-off episodes.
        </p>
        <.link
          :for={{dom_id, show} <- @streams.shows}
          id={dom_id}
          navigate={~p"/shows/#{show.id}"}
          class="card border border-base-300 bg-base-100 shadow-sm transition hover:border-primary"
        >
          <div class="card-body gap-1">
            <h2 class="card-title">
              {show.name}
              <span
                :if={show.publishable}
                id={"publishable-#{show.id}"}
                class="badge badge-success badge-soft"
              >
                <.icon name="hero-rss" class="size-3" /> Publishable
              </span>
              <span :if={!show.publishable} id={"private-#{show.id}"} class="badge badge-ghost">
                <.icon name="hero-lock-closed" class="size-3" /> Private
              </span>
            </h2>
            <p :if={show.description not in [nil, ""]} class="line-clamp-2 text-sm opacity-80">
              {show.description}
            </p>
            <p id={"episode-count-#{show.id}"} class="text-sm opacity-70">
              {episode_count(@counts, show.id)}
            </p>
          </div>
        </.link>
      </div>
    </Layouts.app>
    """
  end

  defp episode_count(counts, id) do
    case Map.get(counts, id, 0) do
      1 -> "1 episode"
      n -> "#{n} episodes"
    end
  end
end
