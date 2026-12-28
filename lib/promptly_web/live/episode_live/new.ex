defmodule PromptlyWeb.EpisodeLive.New do
  use PromptlyWeb, :live_view

  import PromptlyWeb.EpisodeComponents

  alias Promptly.{Analysis, Episodes, Shows}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "New episode", shows: Shows.list_shows(), busy: false, error: nil)
     |> assign(form: to_form(%{"script" => "", "show_id" => ""}, as: :episode))}
  end

  @impl true
  def handle_event("validate", %{"episode" => params}, socket) do
    {:noreply, assign(socket, form: to_form(params, as: :episode))}
  end

  def handle_event("analyze", _params, %{assigns: %{busy: true}} = socket),
    do: {:noreply, socket}

  def handle_event("analyze", %{"episode" => params}, socket) do
    script = params["script"] || ""

    if String.trim(script) == "" do
      {:noreply, assign(socket, form: to_form(params, as: :episode), error: :empty_script)}
    else
      {:noreply,
       socket
       |> assign(form: to_form(params, as: :episode), busy: true, error: nil)
       |> start_async(:analyze, fn -> Analysis.analyze_and_describe(script) end)}
    end
  end

  @impl true
  def handle_async(:analyze, {:ok, {:ok, result}}, socket) do
    params = socket.assigns.form.params

    with {:ok, episode} <-
           Episodes.create_episode(%{script: params["script"], show_id: params["show_id"]}),
         {:ok, episode} <- Episodes.save_analysis(episode, result, result.responses) do
      {:noreply, push_navigate(socket, to: ~p"/episodes/#{episode.id}/cast")}
    else
      {:error, reason} -> {:noreply, assign(socket, busy: false, error: reason)}
    end
  end

  def handle_async(:analyze, {:ok, {:error, reason}}, socket),
    do: {:noreply, assign(socket, busy: false, error: reason)}

  def handle_async(:analyze, {:exit, reason}, socket),
    do: {:noreply, assign(socket, busy: false, error: "Analysis crashed: " <> inspect(reason))}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:new}>
      <div class="flex items-center gap-3">
        <h1 class="text-2xl font-bold tracking-tight">New episode</h1>
        <.link navigate={~p"/"} class="link link-hover ml-auto text-sm">Back to episodes</.link>
      </div>

      <.error_box :if={@error == :ai_not_configured} id="analyze-error">
        {format_error(:ai_not_configured)}
        <.link id="settings-link" navigate={~p"/settings"} class="link font-medium">
          Open settings
        </.link>
        to add the endpoint and model.
      </.error_box>
      <.error_box
        :if={@error && @error != :ai_not_configured}
        id="analyze-error"
        message={format_error(@error)}
      />

      <.form
        for={@form}
        id="new-episode-form"
        phx-change="validate"
        phx-submit="analyze"
        class="space-y-4"
      >
        <.input
          field={@form[:show_id]}
          id="episode-show"
          type="select"
          label="Show"
          options={[{"One-off (no show)", ""} | Enum.map(@shows, &{&1.name, &1.id})]}
          disabled={@busy}
        />
        <.input
          field={@form[:script]}
          id="episode-script"
          type="textarea"
          label="Script"
          rows="18"
          placeholder="Paste the script here. Speaker labels, stage directions and [cues] are fine."
          readonly={@busy}
          class="textarea w-full font-mono text-sm"
        />

        <div class="flex flex-wrap items-center gap-3">
          <button
            id="analyze-button"
            type="submit"
            class="btn btn-primary"
            disabled={@busy}
            phx-disable-with="Analyzing..."
          >
            <.icon name="hero-sparkles" /> Analyze
          </button>
          <p
            :if={@busy}
            id="analyze-busy"
            role="status"
            class="flex items-center gap-2 text-sm"
          >
            <span class="loading loading-spinner loading-sm"></span>
            The AI is reading the script. Long scripts can take a minute or two.
          </p>
        </div>
      </.form>
    </Layouts.app>
    """
  end
end
