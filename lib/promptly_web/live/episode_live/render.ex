defmodule PromptlyWeb.EpisodeLive.Render do
  use PromptlyWeb, :live_view

  import PromptlyWeb.RenderComponents

  alias Promptly.{Episodes, Publishing, Rendering}

  @busy [:queued, :recording, :stitching]

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case load_episode(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "That episode does not exist.")
         |> push_navigate(to: ~p"/")}

      episode ->
        if connected?(socket), do: Rendering.subscribe(episode.id)

        {:ok,
         socket
         |> assign(page_title: "Generate: #{episode.title || "Episode"}")
         |> assign(episode: episode, progress: Rendering.progress(episode.id), notice: nil)
         |> load_results()}
    end
  end

  defp load_episode(id) do
    case Integer.parse(to_string(id)) do
      {int, ""} -> Episodes.get_episode(int)
      _ -> nil
    end
  end

  # Versions, the published one and the line list with each line's current recording.
  defp load_results(socket) do
    episode = Episodes.get_episode!(socket.assigns.episode.id)

    published_id =
      case Publishing.status(episode.id) do
        {:published, pub} -> pub.version_id
        :unpublished -> nil
      end

    rows =
      Enum.map(episode.lines, fn line ->
        %{line: line, recording: line.kind == "speech" && Rendering.get_recording(line.id)}
      end)

    assign(socket,
      episode: episode,
      versions: Rendering.list_versions(episode.id),
      published_version_id: published_id,
      rows: rows
    )
  end

  defp busy?(progress), do: progress.stage in @busy

  @impl true
  def handle_event("generate", _params, socket) do
    {:noreply, start(socket)}
  end

  def handle_event("redo", %{"id" => id}, socket) do
    line = Enum.find(socket.assigns.episode.lines, &(Integer.to_string(&1.id) == id))

    cond do
      is_nil(line) ->
        {:noreply, assign(socket, notice: {:error, "That line is not part of this episode."})}

      busy?(socket.assigns.progress) ->
        {:noreply, assign(socket, notice: {:error, "A render is already in progress."})}

      true ->
        {:noreply, enqueue(socket, Rendering.start_redo(line.id), "Re-recording the line")}
    end
  end

  def handle_event("delete_version", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.versions, &(Integer.to_string(&1.id) == id)) do
      nil ->
        {:noreply, socket}

      version ->
        case Rendering.delete_version(version) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign(notice: {:info, "Version #{version.number} deleted."})
             |> load_results()}

          {:error, :published} ->
            {:noreply,
             assign(socket,
               notice:
                 {:error,
                  "Version #{version.number} is published and cannot be deleted. Unpublish the episode first."}
             )}
        end
    end
  end

  defp start(socket) do
    enqueue(socket, Rendering.start_render(socket.assigns.episode.id), "Starting")
  end

  defp enqueue(socket, {:ok, %{conflict?: true}}, _message) do
    assign(socket, notice: {:error, "A render is already in progress for this episode."})
  end

  defp enqueue(socket, {:ok, _job}, message) do
    assign(socket,
      notice: nil,
      progress: %{
        done: 0,
        total: socket.assigns.progress.total,
        line_id: nil,
        stage: :queued,
        message: message <> "..."
      }
    )
  end

  defp enqueue(socket, {:error, reason}, _message) do
    assign(socket, notice: {:error, "Could not start the render: #{inspect(reason)}"})
  end

  @impl true
  def handle_info({:render_progress, progress}, socket) do
    socket = assign(socket, progress: progress)

    if progress.stage in [:done, :error],
      do: {:noreply, load_results(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, busy: busy?(assigns.progress), latest: List.first(assigns.versions))

    ~H"""
    <Layouts.app flash={@flash} active={:episodes}>
      <div class="space-y-6">
        <div class="space-y-2">
          <h1 id="episode-title" class="text-2xl font-bold">
            {@episode.title || "Untitled episode"}
          </h1>
          <.episode_steps episode_id={@episode.id} current={:render} />
        </div>

        <section id="generate-section" class="card border border-base-300 bg-base-100">
          <div class="card-body space-y-3">
            <h2 class="card-title">Generate</h2>
            <p class="text-sm opacity-70">
              Each speech line is recorded, then the episode is stitched into a new version.
              Lines that are already recorded are kept and not recorded again.
            </p>

            <.progress_panel progress={@progress} />

            <p
              :if={@notice}
              id="render-notice"
              role="status"
              class={[
                "alert",
                elem(@notice, 0) == :error && "alert-error",
                elem(@notice, 0) == :info && "alert-info"
              ]}
            >
              {elem(@notice, 1)}
            </p>

            <div class="flex flex-wrap gap-2">
              <button
                :if={@progress.stage == :error}
                id="resume-button"
                type="button"
                phx-click="generate"
                class="btn btn-primary"
              >
                <.icon name="hero-arrow-path" class="size-4" /> Resume
              </button>
              <button
                :if={@progress.stage != :error}
                id="generate-button"
                type="button"
                phx-click="generate"
                disabled={@busy}
                class="btn btn-primary"
              >
                <.icon name="hero-play" class="size-4" />
                {if @versions == [], do: "Generate", else: "Generate a new version"}
              </button>
            </div>
          </div>
        </section>

        <section id="listen-section" class="space-y-6">
          <h2 class="text-xl font-semibold">Listen</h2>

          <p :if={@versions == []} id="no-versions" class="text-sm opacity-70">
            Nothing has been generated yet. Press Generate to make the first version.
          </p>

          <div :if={@latest} id="latest-version" class="card border border-base-300 bg-base-100">
            <div class="card-body gap-4 sm:flex-row">
              <img
                id="latest-cover"
                src={~p"/media/covers/#{@latest.id}"}
                alt={"Cover for version #{@latest.number}"}
                class="size-40 rounded-xl bg-base-200 object-cover"
              />
              <div class="min-w-0 flex-1 space-y-2">
                <h3 class="font-semibold">Latest: version {@latest.number}</h3>
                <audio
                  id="latest-audio"
                  controls
                  preload="none"
                  src={~p"/media/versions/#{@latest.id}"}
                  class="w-full"
                ></audio>
                <p class="text-sm opacity-70">
                  {format_duration(@latest.duration_ms)} · {format_size(@latest.size_bytes)}
                </p>
                <.link
                  id="to-publish"
                  navigate={~p"/episodes/#{@episode.id}/publish"}
                  class="btn btn-sm btn-primary btn-soft"
                >
                  <.icon name="hero-globe-alt" class="size-4" /> Go to Publish
                </.link>
              </div>
            </div>
          </div>

          <div :if={@versions != []} id="versions" class="space-y-2">
            <h3 class="font-semibold">All versions</h3>
            <ul class="space-y-2">
              <li
                :for={v <- @versions}
                id={"version-#{v.id}"}
                class="flex flex-wrap items-center gap-3 rounded-xl border border-base-300 p-3"
              >
                <span class="font-medium">Version {v.number}</span>
                <span :if={v.id == @published_version_id} class="badge badge-success">Published</span>
                <span class="text-sm opacity-70">
                  {format_duration(v.duration_ms)} · {format_size(v.size_bytes)} · {format_time(
                    v.inserted_at
                  )}
                </span>
                <audio
                  id={"version-audio-#{v.id}"}
                  controls
                  preload="none"
                  src={~p"/media/versions/#{v.id}"}
                  class="h-10 max-w-full flex-1"
                ></audio>
                <button
                  id={"delete-version-#{v.id}"}
                  type="button"
                  phx-click="delete_version"
                  phx-value-id={v.id}
                  data-confirm={"Delete version #{v.number}? This removes its audio file."}
                  class="btn btn-sm btn-ghost text-error"
                >
                  <.icon name="hero-trash" class="size-4" /> Delete
                </button>
              </li>
            </ul>
          </div>

          <div id="lines" class="space-y-2">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <h3 class="font-semibold">Lines</h3>
              <.link
                id="to-review"
                navigate={~p"/episodes/#{@episode.id}/review"}
                class="link text-sm"
              >
                Edit lines in Review
              </.link>
            </div>
            <p class="text-sm opacity-70">
              Redo a line to record only that line again. A new version is stitched afterwards.
            </p>
            <ul class="space-y-2">
              <li
                :for={row <- @rows}
                id={"line-#{row.line.id}"}
                class={[
                  "rounded-xl border p-3",
                  if(@progress.line_id == row.line.id and @busy,
                    do: "border-primary bg-primary/5",
                    else: "border-base-300"
                  )
                ]}
              >
                <%= if row.line.kind == "cue" do %>
                  <p class="text-sm opacity-70">
                    <.icon name="hero-musical-note" class="size-4" />
                    Cue: {row.line.cue_name || "unnamed"}
                  </p>
                <% else %>
                  <div class="flex flex-wrap items-start gap-3">
                    <div class="min-w-0 flex-1 space-y-1">
                      <p class="text-sm font-semibold">
                        {(row.line.character && row.line.character.name) || "Unknown"}
                      </p>
                      <p class="text-sm">{row.line.spoken_text}</p>
                    </div>
                    <div class="flex flex-wrap items-center gap-2">
                      <audio
                        :if={row.recording}
                        id={"line-audio-#{row.line.id}"}
                        controls
                        preload="none"
                        src={~p"/media/recordings/#{row.recording.id}"}
                        class="h-10"
                      ></audio>
                      <span
                        :if={!row.recording}
                        id={"line-pending-#{row.line.id}"}
                        class="badge badge-ghost"
                      >
                        Not recorded
                      </span>
                      <button
                        id={"redo-#{row.line.id}"}
                        type="button"
                        phx-click="redo"
                        phx-value-id={row.line.id}
                        disabled={@busy}
                        class="btn btn-sm btn-soft"
                      >
                        <.icon name="hero-arrow-path" class="size-4" /> Redo this line
                      </button>
                    </div>
                  </div>
                <% end %>
              </li>
            </ul>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
