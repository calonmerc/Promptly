defmodule PromptlyWeb.EpisodeLive.Script do
  @moduledoc "Replace an episode's script and analyze the new one from scratch."
  use PromptlyWeb, :live_view

  import PromptlyWeb.EpisodeComponents

  alias Promptly.{Episodes, Pipeline}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case parse_int(id) && Episodes.get_episode(parse_int(id)) do
      nil -> not_found(socket)
      false -> not_found(socket)
      episode -> {:ok, socket |> assign(page_title: "Replace script") |> assign_episode(episode)}
    end
  end

  defp not_found(socket),
    do: {:ok, socket |> put_flash(:error, "Episode not found.") |> push_navigate(to: ~p"/")}

  defp assign_episode(socket, episode) do
    assign(socket,
      episode: episode,
      busy: false,
      error: nil,
      form: to_form(%{"script" => episode.source_script || ""}, as: :episode),
      recordings?: episode.status in ~w(cast reviewed rendered)
    )
  end

  @impl true
  def handle_event("validate", %{"episode" => params}, socket),
    do: {:noreply, assign(socket, form: to_form(params, as: :episode))}

  def handle_event("replace", _params, %{assigns: %{busy: true}} = socket),
    do: {:noreply, socket}

  def handle_event("replace", %{"episode" => params}, socket) do
    script = params["script"] || ""
    episode = socket.assigns.episode
    form = to_form(params, as: :episode)

    cond do
      String.trim(script) == "" ->
        {:noreply, assign(socket, form: form, error: :empty_script)}

      Pipeline.busy?(episode.id) ->
        {:noreply,
         assign(socket,
           form: form,
           error: "This episode is being processed right now. Try again when it has finished."
         )}

      true ->
        {:noreply,
         socket
         |> assign(form: form, busy: true, error: nil)
         |> start_async(:replace, fn -> Pipeline.reanalyze(episode, script) end)}
    end
  end

  @impl true
  def handle_async(:replace, {:ok, {:ok, episode}}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, "Script replaced and analyzed again.")
     |> push_navigate(to: ~p"/episodes/#{episode.id}/cast")}
  end

  def handle_async(:replace, {:ok, {:error, reason}}, socket),
    do: {:noreply, assign(socket, busy: false, error: reason)}

  def handle_async(:replace, {:exit, reason}, socket),
    do: {:noreply, assign(socket, busy: false, error: "Analysis crashed: " <> inspect(reason))}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:episodes}>
      <div class="flex flex-wrap items-center gap-3">
        <div class="min-w-0">
          <h1 class="text-2xl font-bold tracking-tight">Replace script</h1>
          <p id="episode-name" class="truncate text-sm opacity-70">{episode_name(@episode)}</p>
        </div>
        <div class="ml-auto"><.steps episode={@episode} current={:cast} /></div>
      </div>

      <div id="replace-warning" class="alert alert-warning">
        <.icon name="hero-exclamation-triangle" class="size-5 shrink-0" />
        <div>
          The new script is analyzed from scratch. Lines, line edits and recordings are replaced, and
          so are the title, summary and show notes. Characters with the same name keep their voice,
          and the ones you edited keep their edits. Finished versions and anything published stay as
          they are. If the analysis fails, nothing changes.
        </div>
      </div>

      <.error_box :if={@error == :ai_not_configured} id="replace-error">
        {format_error(:ai_not_configured)}
        <.link navigate={~p"/settings"} class="link font-medium">Open settings</.link>
      </.error_box>
      <.error_box
        :if={@error && @error != :ai_not_configured}
        id="replace-error"
        message={format_error(@error)}
      />

      <.form
        for={@form}
        id="replace-script-form"
        phx-change="validate"
        phx-submit="replace"
        class="space-y-4"
      >
        <.input
          field={@form[:script]}
          id="episode-script"
          type="textarea"
          label="Script"
          rows="18"
          readonly={@busy}
          class="textarea w-full font-mono text-sm"
        />

        <div class="flex flex-wrap items-center gap-3">
          <button
            id="replace-button"
            type="submit"
            class="btn btn-primary"
            disabled={@busy}
            data-confirm={
              if @recordings?,
                do: "This deletes the line edits and recordings of this episode. Replace the script?"
            }
          >
            <.icon name="hero-sparkles" /> Replace and analyze
          </button>
          <.link navigate={~p"/episodes/#{@episode.id}/cast"} class="btn btn-ghost">Cancel</.link>
          <p :if={@busy} id="replace-busy" role="status" class="flex items-center gap-2 text-sm">
            <span class="loading loading-spinner loading-sm"></span>
            The AI is reading the script. Long scripts can take a minute or two.
          </p>
        </div>
      </.form>
    </Layouts.app>
    """
  end
end
