defmodule PromptlyWeb.EpisodeLive.Publish do
  use PromptlyWeb, :live_view

  import PromptlyWeb.RenderComponents

  alias Promptly.{Episodes, Publishing, Rendering, Settings}
  alias Promptly.Shows.Show

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case load_episode(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "That episode does not exist.")
         |> push_navigate(to: ~p"/")}

      episode ->
        {:ok,
         socket
         |> assign(page_title: "Publish: #{episode.title || "Episode"}")
         |> assign(episode: episode, notice: nil)
         |> load_state()}
    end
  end

  defp load_episode(id) do
    case Integer.parse(to_string(id)) do
      {int, ""} -> Episodes.get_episode(int)
      _ -> nil
    end
  end

  # The feed an episode belongs to: a publishable show, the one-offs feed, or none (private).
  defp scope(%{one_off: true}), do: :one_offs
  defp scope(%{show: nil}), do: :one_offs
  defp scope(%{show: %Show{publishable: true} = show}), do: show
  defp scope(_), do: :private

  defp load_state(socket) do
    episode = Episodes.get_episode!(socket.assigns.episode.id)
    scope = scope(episode)
    versions = Rendering.list_versions(episode.id)
    status = Publishing.status(episode.id)
    s3? = Settings.s3_configured?(Settings.get())

    published_version =
      case status do
        {:published, pub} -> Enum.find(versions, &(&1.id == pub.version_id))
        :unpublished -> nil
      end

    newest = List.first(versions)

    assign(socket,
      episode: episode,
      scope: scope,
      versions: versions,
      status: status,
      published_version: published_version,
      newer_unpublished?: not is_nil(published_version) and newest.id != published_version.id,
      s3?: s3?,
      feed_url: if(scope != :private and s3?, do: Publishing.feed_url(scope)),
      audio_url: audio_url(status, s3?),
      warnings: warnings(scope, s3?)
    )
  end

  defp audio_url({:published, %{audio_key: key}}, true) when is_binary(key),
    do: Publishing.object_url(key)

  defp audio_url(_, _), do: nil

  # Missing S3 settings get their own message with a link, so drop the generic one.
  defp warnings(:private, _), do: []

  defp warnings(scope, _s3?) do
    case Publishing.validate_feed_ready(scope) do
      :ok -> []
      {:error, messages} -> Enum.reject(messages, &String.contains?(&1, "S3"))
    end
  end

  @impl true
  def handle_event("publish", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.versions, &(Integer.to_string(&1.id) == id)) do
      nil ->
        {:noreply, assign(socket, notice: {:error, "That version no longer exists."})}

      version ->
        case Publishing.publish(socket.assigns.episode.id, version.id) do
          {:ok, _pub} ->
            {:noreply,
             socket
             |> assign(notice: {:info, "Version #{version.number} is published."})
             |> load_state()}

          {:error, reason} ->
            {:noreply, assign(socket, notice: {:error, error_text(reason)})}
        end
    end
  end

  def handle_event("unpublish", _params, socket) do
    case Publishing.unpublish(socket.assigns.episode.id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(notice: {:info, "The episode is unpublished and removed from the feed."})
         |> load_state()}

      {:error, reason} ->
        {:noreply, assign(socket, notice: {:error, error_text(reason)})}
    end
  end

  @doc false
  def error_text(:episode_not_found), do: "That episode no longer exists."
  def error_text(:version_not_found), do: "That version no longer exists."
  def error_text(:version_not_in_episode), do: "That version belongs to a different episode."
  def error_text(:private_show), do: "This show is private; it has no feed."
  def error_text(:not_published), do: "This episode is not published."

  def error_text(:s3_not_configured),
    do: "Storage is not set up yet. Add your S3 details in Settings first."

  def error_text(:version_size_missing),
    do: "This version has no recorded file size. Generate a new version and publish that."

  def error_text({:missing_file, _}),
    do: "The audio or cover file for this version is missing from disk. Generate a new version."

  def error_text({:size_mismatch, recorded, actual}),
    do:
      "The audio file on disk (#{actual} bytes) does not match what was recorded (#{recorded} bytes). Generate a new version."

  def error_text(reason) when is_binary(reason), do: reason
  def error_text(reason), do: "Publishing failed: #{inspect(reason)}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:episodes}>
      <div class="space-y-6">
        <div class="space-y-2">
          <h1 id="episode-title" class="text-2xl font-bold">
            {@episode.title || "Untitled episode"}
          </h1>
          <.episode_steps episode_id={@episode.id} current={:publish} />
        </div>

        <p
          :if={@notice}
          id="publish-notice"
          role="status"
          class={[
            "alert",
            elem(@notice, 0) == :error && "alert-error",
            elem(@notice, 0) == :info && "alert-success"
          ]}
        >
          {elem(@notice, 1)}
        </p>

        <div :if={@scope == :private} id="private-show" class="alert alert-warning">
          <.icon name="hero-lock-closed" class="size-5" />
          <span>This show is private; it has no feed. Make the show publishable in its settings to publish episodes.</span>
        </div>

        <div :if={@scope != :private} class="space-y-6">
          <div id="owner-email-warning" class="alert alert-warning">
            <.icon name="hero-exclamation-triangle" class="size-5" />
            <span>{Publishing.owner_email_warning()}</span>
          </div>

          <div :if={!@s3?} id="s3-missing" class="alert alert-error">
            <.icon name="hero-cloud-arrow-up" class="size-5" />
            <span>
              Storage (S3) is not set up, so nothing can be published.
              <.link id="settings-link" navigate={~p"/settings"} class="link font-semibold">
                Open Settings
              </.link>
            </span>
          </div>

          <div :if={@warnings != []} id="feed-warnings" class="alert alert-warning items-start">
            <.icon name="hero-exclamation-circle" class="size-5" />
            <div>
              <p class="font-semibold">The feed is not ready for podcast apps yet:</p>
              <ul class="list-disc pl-5">
                <li :for={{w, i} <- Enum.with_index(@warnings)} id={"feed-warning-#{i}"}>{w}</li>
              </ul>
            </div>
          </div>

          <section id="feed-section" class="card border border-base-300 bg-base-100">
            <div class="card-body space-y-2">
              <h2 class="card-title">Feed</h2>
              <p :if={@feed_url} class="text-sm">
                Feed URL: <code id="feed-url" class="break-all">{@feed_url}</code>
              </p>
              <p :if={!@feed_url} class="text-sm opacity-70">
                The feed address appears once storage is set up.
              </p>
              <p :if={@audio_url} class="text-sm">
                Public audio: <code id="audio-url" class="break-all">{@audio_url}</code>
              </p>
              <p :if={@status == :unpublished} id="not-published" class="text-sm opacity-70">
                This episode is not published.
              </p>
            </div>
          </section>

          <p :if={@newer_unpublished?} id="newer-version-note" class="alert alert-info">
            <.icon name="hero-information-circle" class="size-5" />
            A new version does not replace the published one until you publish it.
          </p>

          <section id="versions-section" class="space-y-2">
            <h2 class="text-xl font-semibold">Versions</h2>
            <p :if={@versions == []} id="no-versions" class="text-sm opacity-70">
              There is nothing to publish yet.
              <.link id="go-render" navigate={~p"/episodes/#{@episode.id}/render"} class="link">
                Generate the episode first.
              </.link>
            </p>
            <ul class="space-y-2">
              <li
                :for={v <- @versions}
                id={"version-#{v.id}"}
                class={[
                  "flex flex-wrap items-center gap-3 rounded-xl border p-3",
                  if(@published_version && @published_version.id == v.id,
                    do: "border-success bg-success/5",
                    else: "border-base-300"
                  )
                ]}
              >
                <span class="font-medium">Version {v.number}</span>
                <span
                  :if={@published_version && @published_version.id == v.id}
                  id={"published-badge-#{v.id}"}
                  class="badge badge-success"
                >
                  Published
                </span>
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
                  :if={!(@published_version && @published_version.id == v.id)}
                  id={"publish-#{v.id}"}
                  type="button"
                  phx-click="publish"
                  phx-value-id={v.id}
                  disabled={!@s3?}
                  data-confirm={"Publish version #{v.number}? It goes into the public feed."}
                  class="btn btn-sm btn-primary"
                >
                  <.icon name="hero-cloud-arrow-up" class="size-4" /> Publish
                </button>
                <button
                  :if={@published_version && @published_version.id == v.id}
                  id={"unpublish-#{v.id}"}
                  type="button"
                  phx-click="unpublish"
                  disabled={!@s3?}
                  data-confirm="Unpublish this episode? It is removed from the feed and its files are deleted from storage."
                  class="btn btn-sm btn-soft btn-error"
                >
                  <.icon name="hero-x-circle" class="size-4" /> Unpublish
                </button>
              </li>
            </ul>
          </section>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
