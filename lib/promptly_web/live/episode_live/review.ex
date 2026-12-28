defmodule PromptlyWeb.EpisodeLive.Review do
  use PromptlyWeb, :live_view

  import PromptlyWeb.EpisodeComponents

  alias Promptly.Analysis.Diff
  alias Promptly.{Episodes, Library, Voices}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    episode = if int = parse_int(id), do: Episodes.get_episode(int)

    if episode do
      Library.auto_assign_cues(episode)
      episode = Episodes.reload(episode)

      {:ok,
       socket
       |> assign(page_title: "Review", save_state: :idle, previewing: MapSet.new())
       |> assign(preview: nil, preview_counter: 0, clips: Library.list_clips())
       |> assign(episode: episode)
       |> assign(meta_form: meta_form(episode))
       |> assign(unmatched: unmatched(episode))
       |> stream(:lines, items(socket, episode), reset: true)}
    else
      {:ok, socket |> put_flash(:error, "Episode not found.") |> push_navigate(to: ~p"/")}
    end
  end

  defp meta_form(episode) do
    to_form(
      %{
        "title" => episode.title || "",
        "summary" => episode.summary || "",
        "show_notes" => episode.show_notes || ""
      },
      as: :meta,
      id: "meta-form"
    )
  end

  defp unmatched(episode), do: Enum.map(Library.unmatched_cues(episode), & &1.id)

  # -- stream items --------------------------------------------------------------

  defp items(socket, episode), do: Enum.map(episode.lines, &item(socket, episode, &1))

  defp item(socket_or_assigns, episode, line) do
    previewing =
      case socket_or_assigns do
        %{assigns: %{previewing: set}} -> MapSet.member?(set, line.id)
        _ -> false
      end

    spoken_diff =
      if line.kind == "speech" and not blank?(line.source_text) and
           Diff.changed?(line.source_text, line.spoken_text),
         do: Diff.words(line.source_text, line.spoken_text)

    form =
      to_form(
        %{
          "id" => line.id,
          "character_id" => line.character_id,
          "spoken_text" => line.spoken_text || "",
          "delivery" => line.delivery || "",
          "gap_ms" => line.gap_ms || 0,
          "clip_id" => line.clip_id
        },
        as: :line,
        id: "line-form-#{line.id}"
      )

    %{
      id: line.id,
      line: line,
      form: form,
      diff: spoken_diff,
      resolution: if(line.kind == "cue", do: Library.cue_resolution(line, episode.show_id)),
      previewing: previewing
    }
  end

  defp restream_one(socket, line_id) do
    line = Episodes.get_line!(line_id)
    stream_insert(socket, :lines, item(socket, socket.assigns.episode, line))
  end

  # Positions changed: reload everything.
  defp reload(socket) do
    episode = Episodes.reload(socket.assigns.episode)

    socket
    |> assign(episode: episode, unmatched: unmatched(episode))
    |> stream(:lines, items(socket, episode), reset: true)
  end

  defp refresh_unmatched(socket),
    do: assign(socket, unmatched: unmatched(socket.assigns.episode))

  # -- events --------------------------------------------------------------------

  @impl true
  def handle_event("save_meta", %{"meta" => params}, socket) do
    attrs = Map.take(params, ~w(title summary show_notes))

    case Episodes.update_episode(socket.assigns.episode, attrs) do
      {:ok, episode} -> {:noreply, assign(socket, episode: episode, save_state: :saved)}
      {:error, reason} -> {:noreply, saving_failed(socket, reason)}
    end
  end

  def handle_event("save_line", %{"line" => %{"id" => id} = params}, socket) do
    with %{} = line <- own_line(socket, id),
         {:ok, line} <- maybe_set_clip(line, params),
         {:ok, _} <- Episodes.update_line(line, line_attrs(line, params)) do
      {:noreply,
       socket
       |> assign(save_state: :saved)
       |> restream_one(line.id)
       |> refresh_unmatched()}
    else
      nil -> {:noreply, socket}
      {:error, reason} -> {:noreply, saving_failed(socket, reason)}
    end
  end

  def handle_event("drop_cue", %{"id" => id}, socket) do
    with %{kind: "cue"} = line <- own_line(socket, id),
         {:ok, _} <- Episodes.set_cue_clip(line, :drop) do
      {:noreply,
       socket |> assign(save_state: :saved) |> restream_one(line.id) |> refresh_unmatched()}
    else
      {:error, reason} -> {:noreply, saving_failed(socket, reason)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("add_line", %{"after" => after_pos}, socket) do
    episode = socket.assigns.episode
    pos = parse_int(after_pos) || 0

    neighbour = Enum.find(episode.lines, &(&1.position == pos))

    character_id =
      cond do
        neighbour && neighbour.kind == "speech" && neighbour.character_id ->
          neighbour.character_id

        true ->
          episode.characters |> List.first() |> then(&(&1 && &1.id))
      end

    attrs = %{character_id: character_id, spoken_text: "", source_text: ""}

    case Episodes.add_line(episode, pos, attrs) do
      {:ok, _} -> {:noreply, socket |> assign(save_state: :saved) |> reload()}
      {:error, reason} -> {:noreply, saving_failed(socket, reason)}
    end
  end

  def handle_event("delete_line", %{"id" => id}, socket) do
    with %{} = line <- own_line(socket, id),
         {:ok, _} <- Episodes.delete_line(line) do
      {:noreply, socket |> assign(save_state: :saved) |> reload()}
    else
      {:error, reason} -> {:noreply, saving_failed(socket, reason)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("move_line", %{"id" => id, "dir" => dir}, socket) when dir in ~w(up down) do
    with %{} = line <- own_line(socket, id),
         {:ok, _} <- Episodes.move_line(line, String.to_existing_atom(dir)) do
      {:noreply, socket |> assign(save_state: :saved) |> reload()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("preview_line", %{"id" => id}, socket) do
    with %{kind: "speech"} = line <- own_line(socket, id),
         false <- MapSet.member?(socket.assigns.previewing, line.id) do
      voice = line.character && line.character.voice_id

      cond do
        is_nil(voice) ->
          {:noreply,
           put_flash(socket, :error, "Cast a voice for this character before previewing.")}

        blank?(line.spoken_text) ->
          {:noreply, put_flash(socket, :error, "This line has no spoken text yet.")}

        true ->
          text = line.spoken_text
          delivery = if blank?(line.delivery), do: nil, else: line.delivery

          {:noreply,
           socket
           |> assign(previewing: MapSet.put(socket.assigns.previewing, line.id))
           |> restream_one(line.id)
           |> start_async({:preview, line.id}, fn ->
             Voices.preview(voice, text, instructions: delivery)
           end)}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("continue", _params, socket) do
    cond do
      socket.assigns.unmatched != [] ->
        {:noreply,
         put_flash(socket, :error, "Assign a clip to every cue, or drop it, before continuing.")}

      true ->
        case Episodes.update_episode(socket.assigns.episode, %{status: "reviewed"}) do
          {:ok, episode} ->
            {:noreply, push_navigate(socket, to: ~p"/episodes/#{episode.id}/render")}

          {:error, reason} ->
            {:noreply, saving_failed(socket, reason)}
        end
    end
  end

  @impl true
  def handle_async({:preview, line_id}, result, socket) do
    socket =
      socket
      |> assign(previewing: MapSet.delete(socket.assigns.previewing, line_id))
      |> restream_one(line_id)

    case result do
      {:ok, {:ok, wav}} ->
        n = socket.assigns.preview_counter + 1
        line = Episodes.get_line!(line_id)

        {:noreply,
         assign(socket,
           preview_counter: n,
           preview: %{n: n, src: wav_data_uri(wav), label: preview_label(line)}
         )}

      {:ok, {:error, reason}} ->
        {:noreply, put_flash(socket, :error, "Preview failed. " <> format_error(reason))}

      {:exit, reason} ->
        {:noreply, put_flash(socket, :error, "Preview crashed: " <> inspect(reason))}
    end
  end

  defp preview_label(line) do
    name = if line.character, do: line.character.name, else: "Line"
    "#{name}, line #{line.position}"
  end

  # -- helpers -------------------------------------------------------------------

  defp own_line(socket, id) do
    with int when is_integer(int) <- parse_int(id),
         line = Episodes.get_line!(int),
         true <- line.episode_id == socket.assigns.episode.id do
      line
    else
      _ -> nil
    end
  rescue
    Ecto.NoResultsError -> nil
  end

  defp maybe_set_clip(%{kind: "cue"} = line, %{"clip_id" => clip}) do
    new = parse_int(clip)

    if new == line.clip_id,
      do: {:ok, line},
      else: Episodes.set_cue_clip(line, new)
  end

  defp maybe_set_clip(line, _params), do: {:ok, line}

  defp line_attrs(%{kind: "cue"}, params), do: gap(params, %{})

  defp line_attrs(_line, params) do
    %{
      character_id: parse_int(params["character_id"]),
      spoken_text: params["spoken_text"] || "",
      delivery: nilify(params["delivery"])
    }
    |> then(&gap(params, &1))
  end

  defp gap(params, attrs) do
    case parse_int(params["gap_ms"]) do
      nil -> attrs
      ms -> Map.put(attrs, :gap_ms, ms)
    end
  end

  defp nilify(text), do: if(blank?(text), do: nil, else: text)

  defp saving_failed(socket, reason),
    do: assign(socket, save_state: {:error, format_error(reason)})

  defp diff_class(:eq), do: ""
  defp diff_class(:del), do: "bg-error/15 text-error line-through"
  defp diff_class(:ins), do: "bg-success/20 text-success font-medium"

  # -- render --------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:episodes}>
      <div class="flex flex-wrap items-center gap-3">
        <div class="min-w-0">
          <h1 class="text-2xl font-bold tracking-tight">Review</h1>
          <p id="episode-name" class="truncate text-sm opacity-70">{episode_name(@episode)}</p>
        </div>
        <div class="ml-auto"><.steps episode={@episode} current={:review} /></div>
      </div>

      <div
        :if={@episode.warnings != []}
        id="warnings"
        role="alert"
        class="alert alert-warning items-start"
      >
        <.icon name="hero-exclamation-triangle" class="mt-0.5 size-5 shrink-0" />
        <div>
          <p class="font-semibold">Check these before you continue</p>
          <ul class="mt-1 list-disc space-y-1 pl-5 text-sm">
            <li :for={{w, i} <- Enum.with_index(@episode.warnings)} id={"warning-#{i}"}>{w}</li>
          </ul>
        </div>
      </div>

      <div
        :if={@unmatched != []}
        id="unmatched-cues"
        role="alert"
        class="alert alert-error items-start"
      >
        <.icon name="hero-musical-note" class="mt-0.5 size-5 shrink-0" />
        <p>
          {length(@unmatched)} cue{if length(@unmatched) == 1, do: "", else: "s"} still need a clip or must be dropped. They are marked in red below.
        </p>
      </div>

      <.form
        for={@meta_form}
        id="meta-form"
        phx-change="save_meta"
        class="space-y-2 rounded-box border border-base-300 bg-base-100 p-4"
      >
        <.input
          field={@meta_form[:title]}
          id="meta-title"
          type="text"
          label="Title"
          phx-debounce="500"
        />
        <.input
          field={@meta_form[:summary]}
          id="meta-summary"
          type="textarea"
          label="Summary"
          rows="2"
          phx-debounce="500"
        />
        <.input
          field={@meta_form[:show_notes]}
          id="meta-show-notes"
          type="textarea"
          label="Show notes"
          rows="4"
          phx-debounce="500"
        />
      </.form>

      <div class="sticky top-16 z-20 flex flex-wrap items-center gap-3 rounded-box bg-base-100/90 px-3 py-2 backdrop-blur">
        <h2 class="text-lg font-semibold">Lines</h2>
        <span id="save-status" role="status" class="text-sm">
          <span :if={@save_state == :saved} class="text-success">
            <.icon name="hero-check-circle" class="size-4" /> Saved
          </span>
          <span :if={match?({:error, _}, @save_state)} class="text-error">
            Not saved. {elem(@save_state, 1)}
          </span>
        </span>
        <button
          id="add-line-top"
          type="button"
          phx-click="add_line"
          phx-value-after="0"
          class="btn btn-sm ml-auto"
        >
          <.icon name="hero-plus" /> Add line at start
        </button>
      </div>

      <p id="gap-hint" class="text-sm opacity-70">
        Pause is the silence before a line, in milliseconds. A negative pause makes the line start early, cutting in on the previous speaker (down to -600).
      </p>

      <div id="lines" phx-update="stream" class="space-y-3">
        <p
          id="lines-empty"
          class="hidden rounded-box border border-dashed border-base-300 p-6 text-center only:block"
        >
          There are no lines yet. Add one to begin.
        </p>

        <div
          :for={{dom_id, item} <- @streams.lines}
          id={dom_id}
          data-kind={item.line.kind}
          data-changed={to_string(item.diff != nil)}
          class={[
            "space-y-3 rounded-box border bg-base-100 p-4",
            item.diff && "border-warning bg-warning/5",
            item.resolution == :none && "border-error bg-error/5",
            !item.diff && item.resolution != :none && "border-base-300"
          ]}
        >
          <div class="flex flex-wrap items-center gap-2">
            <span class="badge badge-ghost badge-sm font-mono">{item.line.position}</span>
            <span :if={item.line.kind == "cue"} class="badge badge-info badge-sm">
              <.icon name="hero-musical-note" class="size-3" /> Cue
            </span>
            <span :if={item.diff} id={"line-#{item.id}-changed"} class="badge badge-warning badge-sm">
              Spoken text differs from the script
            </span>
            <div class="ml-auto flex items-center gap-1">
              <button
                id={"line-#{item.id}-up"}
                type="button"
                phx-click="move_line"
                phx-value-id={item.id}
                phx-value-dir="up"
                class="btn btn-ghost btn-xs"
                aria-label="Move up"
              >
                <.icon name="hero-arrow-up" />
              </button>
              <button
                id={"line-#{item.id}-down"}
                type="button"
                phx-click="move_line"
                phx-value-id={item.id}
                phx-value-dir="down"
                class="btn btn-ghost btn-xs"
                aria-label="Move down"
              >
                <.icon name="hero-arrow-down" />
              </button>
              <button
                id={"line-#{item.id}-add"}
                type="button"
                phx-click="add_line"
                phx-value-after={item.line.position}
                class="btn btn-ghost btn-xs"
                aria-label="Add line below"
              >
                <.icon name="hero-plus" />
              </button>
              <button
                id={"line-#{item.id}-delete"}
                type="button"
                phx-click="delete_line"
                phx-value-id={item.id}
                data-confirm="Delete this line?"
                class="btn btn-ghost btn-xs text-error"
                aria-label="Delete line"
              >
                <.icon name="hero-trash" />
              </button>
            </div>
          </div>

          <.form for={item.form} id={"line-form-#{item.id}"} phx-change="save_line" class="space-y-2">
            <input type="hidden" name="line[id]" value={item.id} />

            <%= if item.line.kind == "cue" do %>
              <p class="text-sm">
                Cue
                <span id={"line-#{item.id}-cue-name"} class="font-mono font-semibold">
                  {item.line.cue_name || item.line.source_text}
                </span>
              </p>
              <div class="flex flex-wrap items-end gap-3">
                <div class="min-w-56 flex-1">
                  <.input
                    field={item.form[:clip_id]}
                    id={"line-#{item.id}-clip"}
                    type="select"
                    label="Clip"
                    prompt="Automatic (remembered or matching clip)"
                    options={Enum.map(@clips, &{"#{&1.name} (#{&1.kind})", &1.id})}
                  />
                </div>
                <button
                  id={"line-#{item.id}-drop"}
                  type="button"
                  phx-click="drop_cue"
                  phx-value-id={item.id}
                  class="btn mb-2"
                >
                  <.icon name="hero-x-mark" /> Drop cue
                </button>
              </div>
              <p id={"line-#{item.id}-cue-state"} class="text-sm">
                <span :if={item.resolution == :none} class="font-medium text-error">
                  Needs a clip. Choose one or drop the cue.
                </span>
                <span :if={item.resolution == :drop} class="opacity-70">
                  Dropped. Nothing will play here.
                </span>
                <span :if={match?({:clip, _}, item.resolution)} class="opacity-70">
                  Plays {elem(item.resolution, 1).name}.
                </span>
              </p>
            <% else %>
              <div class="grid gap-3 sm:grid-cols-[14rem_1fr]">
                <.input
                  field={item.form[:character_id]}
                  id={"line-#{item.id}-character"}
                  type="select"
                  label="Character"
                  prompt="No character"
                  options={Enum.map(@episode.characters, &{&1.name, &1.id})}
                />
                <div>
                  <span class="label mb-1">Script text</span>
                  <p
                    id={"line-#{item.id}-source"}
                    class="rounded-lg bg-base-200 px-3 py-2 text-sm opacity-80"
                  >
                    <%= if blank?(item.line.source_text) do %>
                      <em>Added by you, not in the script.</em>
                    <% else %>
                      {item.line.source_text}
                    <% end %>
                  </p>
                </div>
              </div>

              <.input
                field={item.form[:spoken_text]}
                id={"line-#{item.id}-spoken"}
                type="textarea"
                label="Spoken text"
                rows="2"
                phx-debounce="500"
              />

              <p
                :if={item.diff}
                id={"line-#{item.id}-diff"}
                class="rounded-lg border border-warning/40 bg-base-100 px-3 py-2 text-sm leading-relaxed"
              >
                <span :for={{op, text} <- item.diff} data-op={op} class={diff_class(op)}>{text}</span>{" "}
              </p>

              <div class="grid gap-3 sm:grid-cols-[1fr_10rem]">
                <.input
                  field={item.form[:delivery]}
                  id={"line-#{item.id}-delivery"}
                  type="text"
                  label="Delivery note"
                  placeholder="e.g. laughing, quietly"
                  phx-debounce="500"
                />
                <.input
                  field={item.form[:gap_ms]}
                  id={"line-#{item.id}-gap"}
                  type="number"
                  label="Pause (ms)"
                  step="50"
                  min="-600"
                  max="3000"
                  phx-debounce="500"
                />
              </div>
            <% end %>

            <.input
              :if={item.line.kind == "cue"}
              field={item.form[:gap_ms]}
              id={"line-#{item.id}-gap"}
              type="number"
              label="Pause (ms)"
              step="50"
              min="-600"
              max="3000"
              phx-debounce="500"
            />
          </.form>

          <button
            :if={item.line.kind == "speech"}
            id={"line-#{item.id}-preview"}
            type="button"
            phx-click="preview_line"
            phx-value-id={item.id}
            class="btn btn-sm"
            disabled={item.previewing}
          >
            <span :if={item.previewing} class="loading loading-spinner loading-xs"></span>
            <.icon :if={not item.previewing} name="hero-play" />
            {if item.previewing, do: "Generating...", else: "Preview voice"}
          </button>
        </div>
      </div>

      <div
        :if={@preview}
        id="preview-player"
        class="sticky bottom-4 z-20 flex flex-wrap items-center gap-3 rounded-box border border-base-300 bg-base-100 p-3 shadow-lg"
      >
        <span id="preview-label" class="text-sm font-medium">{@preview.label}</span>
        <audio
          id={"preview-audio-#{@preview.n}"}
          src={@preview.src}
          controls
          autoplay
          class="min-w-0 flex-1"
        />
      </div>

      <div class="flex flex-wrap items-center gap-3 pt-2">
        <.link id="back-to-cast" navigate={~p"/episodes/#{@episode.id}/cast"} class="btn">
          <.icon name="hero-arrow-left" /> Back to cast
        </.link>
        <button id="continue" type="button" phx-click="continue" class="btn btn-primary">
          Continue to render <.icon name="hero-arrow-right" />
        </button>
      </div>
    </Layouts.app>
    """
  end
end
