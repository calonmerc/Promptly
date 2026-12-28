defmodule PromptlyWeb.EpisodesLive do
  use PromptlyWeb, :live_view

  import PromptlyWeb.EpisodeComponents

  alias Promptly.{Episodes, Shows}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Episodes", shows: Shows.list_shows(), filter: "all")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filter = params["show"] || "all"
    {:noreply, socket |> assign(filter: filter) |> load()}
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    path = if filter in ["", "all"], do: ~p"/", else: ~p"/?#{[show: filter]}"
    {:noreply, push_patch(socket, to: path)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    with id when is_integer(id) <- parse_int(id),
         %{} = episode <- Episodes.get_episode(id),
         {:ok, _} <- Episodes.delete_episode(episode) do
      {:noreply, socket |> put_flash(:info, "Episode deleted.") |> load()}
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not delete that episode.")}
    end
  end

  defp load(socket) do
    opts =
      case socket.assigns.filter do
        "all" -> []
        "one-off" -> [show_id: nil]
        id -> if int = parse_int(id), do: [show_id: int], else: []
      end

    episodes = Episodes.list_episodes(opts)

    groups =
      episodes
      |> Enum.group_by(& &1.show_id)
      |> Enum.map(fn {show_id, eps} ->
        {show_id, if(show_id, do: hd(eps).show.name, else: "One-offs"), eps}
      end)
      |> Enum.sort_by(fn {show_id, name, _} -> {is_nil(show_id), String.downcase(name)} end)

    assign(socket, groups: groups, empty?: episodes == [])
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:episodes}>
      <div class="flex flex-wrap items-center gap-3">
        <h1 class="text-2xl font-bold tracking-tight">Episodes</h1>
        <form id="filter-form" phx-change="filter" class="ml-auto">
          <label class="sr-only" for="filter-select">Filter by show</label>
          <select id="filter-select" name="filter" class="select select-sm">
            <option value="all" selected={@filter == "all"}>All episodes</option>
            <option value="one-off" selected={@filter == "one-off"}>One-offs</option>
            <option
              :for={show <- @shows}
              value={show.id}
              selected={@filter == to_string(show.id)}
            >
              {show.name}
            </option>
          </select>
        </form>
        <.button id="new-episode" variant="primary" navigate={~p"/episodes/new"}>
          <.icon name="hero-plus" /> New episode
        </.button>
      </div>

      <div
        :if={@empty?}
        id="episodes-empty"
        class="rounded-box border border-dashed border-base-300 p-10 text-center"
      >
        <p class="font-medium">No episodes here yet.</p>
        <p class="mt-1 text-sm opacity-70">Paste a script and Promptly turns it into an episode.</p>
      </div>

      <section
        :for={{show_id, name, episodes} <- @groups}
        id={"group-#{show_id || "one-off"}"}
        class="space-y-2"
      >
        <h2 class="text-sm font-semibold uppercase tracking-wide opacity-60">{name}</h2>
        <ul class="divide-y divide-base-300 rounded-box border border-base-300 bg-base-100">
          <li
            :for={episode <- episodes}
            id={"episode-#{episode.id}"}
            class="flex flex-wrap items-center gap-3 px-4 py-3"
          >
            <span
              :if={episode.number}
              id={"episode-#{episode.id}-number"}
              class="w-10 text-right font-mono text-sm opacity-60"
            >
              #{episode.number}
            </span>
            <div class="min-w-0 flex-1">
              <p class="truncate font-medium" id={"episode-#{episode.id}-title"}>
                <.link
                  id={"episode-#{episode.id}-title-link"}
                  navigate={~p"/episodes/#{episode.id}/cast"}
                  class="transition-colors hover:text-primary hover:underline"
                >
                  {if blank?(episode.title), do: "Untitled episode", else: episode.title}
                </.link>
              </p>
              <p :if={not blank?(episode.summary)} class="truncate text-sm opacity-70">
                {episode.summary}
              </p>
            </div>
            <.status_badge status={episode.status} />
            <% next = next_step(episode) %>
            <.button
              :if={next}
              id={"episode-#{episode.id}-next"}
              navigate={elem(next, 1)}
            >
              {elem(next, 0)} <.icon name="hero-arrow-right" />
            </.button>
            <span :if={is_nil(next)} class="text-xs opacity-60">Not analyzed</span>
            <button
              id={"episode-#{episode.id}-delete"}
              type="button"
              phx-click="delete"
              phx-value-id={episode.id}
              data-confirm="Delete this episode and all its audio? This cannot be undone."
              class="btn btn-ghost btn-sm text-error"
              aria-label="Delete episode"
            >
              <.icon name="hero-trash" />
            </button>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
