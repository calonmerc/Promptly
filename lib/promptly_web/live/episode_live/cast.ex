defmodule PromptlyWeb.EpisodeLive.Cast do
  use PromptlyWeb, :live_view

  import PromptlyWeb.EpisodeComponents

  alias Promptly.{Episodes, Voices}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case parse_int(id) && Episodes.get_episode(parse_int(id)) do
      nil ->
        {:ok, socket |> put_flash(:error, "Episode not found.") |> push_navigate(to: ~p"/")}

      false ->
        {:ok, socket |> put_flash(:error, "Episode not found.") |> push_navigate(to: ~p"/")}

      episode ->
        {:ok,
         socket
         |> assign(page_title: "Cast", previewing: MapSet.new(), previews: %{}, errors: %{})
         |> assign(preview_counter: 0, continue_error: nil)
         |> assign_episode(episode)
         |> load_voices(&Voices.list_voices/0)}
    end
  end

  defp assign_episode(socket, episode) do
    speaking = speaking_ids(episode)

    socket
    |> assign(episode: episode, speaking: speaking)
    |> assign(selected: Voices.preselect(episode))
    |> refresh_notes()
  end

  defp speaking_ids(episode) do
    for l <- episode.lines,
        l.kind == "speech",
        l.character_id,
        into: MapSet.new(),
        do: l.character_id
  end

  defp load_voices(socket, fun) do
    case fun.() do
      {:ok, voices} -> assign(socket, voices: voices, voices_error: nil)
      {:error, reason} -> assign(socket, voices: [], voices_error: reason)
    end
  end

  # %{voice_id => boolean}: whether delivery notes are sent, for the voices in use.
  defp refresh_notes(socket) do
    notes =
      for {_char, voice} <- socket.assigns.selected, voice, into: %{} do
        {voice, Voices.instructions_enabled?(voice)}
      end

    assign(socket, notes: notes)
  end

  @impl true
  def handle_event("refresh_voices", _params, socket) do
    socket = load_voices(socket, &Voices.refresh/0)

    # Keep what the person already picked; fill the gaps from remembered casting.
    picked = socket.assigns.selected |> Enum.reject(fn {_, v} -> is_nil(v) end) |> Map.new()
    selected = Map.merge(Voices.preselect(socket.assigns.episode), picked)

    {:noreply, socket |> assign(selected: selected) |> refresh_notes()}
  end

  def handle_event("select", params, socket) do
    selected = merge_picks(socket.assigns.selected, params)

    {:noreply, socket |> assign(selected: selected, continue_error: nil) |> refresh_notes()}
  end

  def handle_event("toggle_notes", %{"voice" => voice}, socket) do
    enabled = not Map.get(socket.assigns.notes, voice, true)

    case Voices.set_instructions_enabled(voice, enabled) do
      {:ok, _} -> {:noreply, refresh_notes(socket)}
      {:error, cs} -> {:noreply, put_flash(socket, :error, format_error(cs))}
    end
  end

  def handle_event("preview", %{"id" => id}, socket) do
    char = find_character(socket, id)
    voice = char && socket.assigns.selected[char.id]
    line = char && Voices.sample_line_for(char, socket.assigns.episode)

    cond do
      is_nil(char) ->
        {:noreply, socket}

      is_nil(voice) ->
        {:noreply, set_error(socket, char.id, "Pick a voice first.")}

      is_nil(line) ->
        {:noreply, set_error(socket, char.id, "This character has no line to preview.")}

      MapSet.member?(socket.assigns.previewing, char.id) ->
        {:noreply, socket}

      true ->
        {:noreply,
         socket
         |> set_error(char.id, nil)
         |> assign(previewing: MapSet.put(socket.assigns.previewing, char.id))
         |> start_async({:preview, char.id}, fn -> Voices.preview(voice, line) end)}
    end
  end

  def handle_event("continue", params, socket) do
    %{episode: episode, speaking: speaking} = socket.assigns
    selected = merge_picks(socket.assigns.selected, params)

    missing =
      for c <- episode.characters, c.id in speaking, is_nil(selected[c.id]), do: c.name

    if missing != [] do
      {:noreply,
       assign(socket,
         continue_error: "Pick a voice for: " <> Enum.join(missing, ", ") <> "."
       )}
    else
      case save_cast(episode, selected) do
        {:ok, _} ->
          {:noreply, push_navigate(socket, to: ~p"/episodes/#{episode.id}/review")}

        {:error, reason} ->
          {:noreply, assign(socket, continue_error: format_error(reason))}
      end
    end
  end

  # The form's `voices[character_id]` values win over what was assigned before.
  defp merge_picks(selected, %{"voices" => voices}) when is_map(voices) do
    Enum.reduce(voices, selected, fn {char_id, voice}, acc ->
      case parse_int(char_id) do
        nil -> acc
        id -> Map.put(acc, id, if(voice == "", do: nil, else: voice))
      end
    end)
  end

  defp merge_picks(selected, _params), do: selected

  defp save_cast(episode, selected) do
    result =
      Enum.reduce_while(episode.characters, :ok, fn c, :ok ->
        voice = selected[c.id]

        with {:ok, _} <- Episodes.set_character_voice(c, voice),
             {:ok, _} <- remember(c, episode, voice) do
          {:cont, :ok}
        else
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    with :ok <- result, do: Episodes.update_episode(episode, %{status: "cast"})
  end

  defp remember(_char, _episode, nil), do: {:ok, nil}
  defp remember(c, episode, voice), do: Voices.remember(c.name, episode.show_id, voice)

  @impl true
  def handle_async({:preview, char_id}, result, socket) do
    socket = assign(socket, previewing: MapSet.delete(socket.assigns.previewing, char_id))

    case result do
      {:ok, {:ok, wav}} ->
        n = socket.assigns.preview_counter + 1

        {:noreply,
         socket
         |> assign(preview_counter: n)
         |> assign(previews: Map.put(socket.assigns.previews, char_id, {n, wav_data_uri(wav)}))}

      {:ok, {:error, reason}} ->
        {:noreply, set_error(socket, char_id, "Preview failed. " <> format_error(reason))}

      {:exit, reason} ->
        {:noreply, set_error(socket, char_id, "Preview crashed: " <> inspect(reason))}
    end
  end

  defp set_error(socket, char_id, nil),
    do: assign(socket, errors: Map.delete(socket.assigns.errors, char_id))

  defp set_error(socket, char_id, msg),
    do: assign(socket, errors: Map.put(socket.assigns.errors, char_id, msg))

  defp find_character(socket, id) do
    int = parse_int(id)
    Enum.find(socket.assigns.episode.characters, &(&1.id == int))
  end

  defp voice_options(voices, selected_id) do
    options = Enum.map(voices, &{&1.name, &1.id})

    if selected_id && not Enum.any?(voices, &(&1.id == selected_id)),
      do: options ++ [{"Unknown voice (#{selected_id})", selected_id}],
      else: options
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:episodes}>
      <div class="flex flex-wrap items-center gap-3">
        <div class="min-w-0">
          <h1 class="text-2xl font-bold tracking-tight">Cast</h1>
          <p id="episode-name" class="truncate text-sm opacity-70">{episode_name(@episode)}</p>
        </div>
        <div class="ml-auto"><.steps episode={@episode} current={:cast} /></div>
      </div>

      <.error_box :if={@voices_error} id="voices-error">
        Could not load voices from the Studio ({format_error(@voices_error)}). Check that it is running, then
        <button id="refresh-voices" type="button" phx-click="refresh_voices" class="btn btn-sm ml-2">
          <.icon name="hero-arrow-path" /> Refresh
        </button>
        <.link navigate={~p"/settings"} class="link ml-2">Studio settings</.link>
      </.error_box>

      <div :if={@voices_error == nil} class="flex justify-end">
        <button
          id="refresh-voices"
          type="button"
          phx-click="refresh_voices"
          class="btn btn-ghost btn-sm"
        >
          <.icon name="hero-arrow-path" /> Refresh voices
        </button>
      </div>

      <div
        :if={@voices_error == nil and @voices == []}
        id="no-voices"
        class="alert alert-warning"
      >
        The Studio has no saved voices yet. Save some voices there, then refresh.
      </div>

      <form id="cast-form" phx-change="select" phx-submit="continue" class="space-y-4">
        <div
          :for={c <- @episode.characters}
          id={"character-#{c.id}"}
          class="space-y-3 rounded-box border border-base-300 bg-base-100 p-4"
        >
          <div class="flex flex-wrap items-baseline gap-2">
            <h2 class="text-lg font-semibold">{c.name}</h2>
            <span :if={c.id not in @speaking} class="badge badge-ghost badge-sm">no lines</span>
          </div>
          <p :if={not blank?(c.description)} class="text-sm">{c.description}</p>
          <dl class="grid gap-x-6 gap-y-1 text-sm sm:grid-cols-2">
            <div :if={not blank?(c.personality)}>
              <dt class="inline font-medium">Personality:</dt>
              <dd id={"character-#{c.id}-personality"} class="inline opacity-80">{c.personality}</dd>
            </div>
            <div :if={not blank?(c.voice_hint)}>
              <dt class="inline font-medium">Voice hint:</dt>
              <dd id={"character-#{c.id}-hint"} class="inline opacity-80">{c.voice_hint}</dd>
            </div>
          </dl>

          <div class="flex flex-wrap items-end gap-3">
            <div class="min-w-56 flex-1">
              <label class="label mb-1" for={"voice-#{c.id}"}>Voice</label>
              <select id={"voice-#{c.id}"} name={"voices[#{c.id}]"} class="w-full select">
                <option value="">Choose a voice</option>
                {Phoenix.HTML.Form.options_for_select(
                  voice_options(@voices, @selected[c.id]),
                  @selected[c.id]
                )}
              </select>
            </div>
            <button
              id={"preview-#{c.id}"}
              type="button"
              phx-click="preview"
              phx-value-id={c.id}
              class="btn"
              disabled={MapSet.member?(@previewing, c.id)}
            >
              <span
                :if={MapSet.member?(@previewing, c.id)}
                class="loading loading-spinner loading-sm"
              ></span>
              <.icon :if={not MapSet.member?(@previewing, c.id)} name="hero-play" />
              {if MapSet.member?(@previewing, c.id), do: "Generating...", else: "Preview"}
            </button>
            <label
              :if={@selected[c.id]}
              class="flex items-center gap-2 pb-2 text-sm"
              for={"notes-#{c.id}"}
            >
              <input
                id={"notes-#{c.id}"}
                type="checkbox"
                class="checkbox checkbox-sm"
                checked={Map.get(@notes, @selected[c.id], true)}
                phx-click="toggle_notes"
                phx-value-voice={@selected[c.id]}
              /> Send delivery notes
            </label>
          </div>

          <p :if={@errors[c.id]} id={"preview-error-#{c.id}"} role="alert" class="text-sm text-error">
            {@errors[c.id]}
          </p>
          <audio
            :if={@previews[c.id]}
            id={"audio-#{c.id}-#{elem(@previews[c.id], 0)}"}
            src={elem(@previews[c.id], 1)}
            controls
            autoplay
            class="w-full"
          />
        </div>

        <p :if={@episode.characters == []} id="no-characters" class="opacity-70">
          The analysis found no characters. Go back and analyze a script with speakers.
        </p>

        <.error_box :if={@continue_error} id="continue-error" message={@continue_error} />

        <div class="flex flex-wrap items-center gap-3">
          <button id="continue" type="submit" class="btn btn-primary">
            Continue to review <.icon name="hero-arrow-right" />
          </button>
        </div>
      </form>
    </Layouts.app>
    """
  end
end
