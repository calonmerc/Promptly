defmodule PromptlyWeb.LibraryLive do
  use PromptlyWeb, :live_view

  import PromptlyWeb.ShowComponents, only: [format_duration: 1]

  alias Promptly.Library

  @accept ~w(audio/*)
  @max_size 50_000_000

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Library", editing: nil, upload_error: nil)
     |> assign(:kinds, Library.kinds())
     |> assign(:max_mb, div(@max_size, 1_000_000))
     |> assign_upload_form(%{"name" => "", "kind" => "sfx", "cues" => ""})
     |> assign_edit_form(nil)
     |> stream(:clips, Library.list_clips())
     |> allow_upload(:clip, accept: @accept, max_entries: 1, max_file_size: @max_size)}
  end

  defp assign_upload_form(socket, params),
    do: assign(socket, upload_form: to_form(params, as: :upload))

  defp assign_edit_form(socket, nil), do: assign(socket, edit_form: nil)

  defp assign_edit_form(socket, params),
    do: assign(socket, edit_form: to_form(params, as: :clip))

  ## Upload

  @impl true
  def handle_event("validate_upload", %{"upload" => params}, socket) do
    {:noreply, socket |> assign(upload_error: nil) |> assign_upload_form(params)}
  end

  def handle_event("upload", %{"upload" => params}, socket) do
    # An entry with an error (too large, wrong type) never finishes; do not consume then.
    if Enum.all?(socket.assigns.uploads.clip.entries, & &1.done?),
      do: upload(socket, params),
      else: {:noreply, assign(socket, upload_error: "The file is not ready or was rejected.")}
  end

  def handle_event("cancel_upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :clip, ref)}

  ## Edit and delete

  def handle_event("edit", %{"id" => id}, socket) do
    clip = Library.get_clip!(id)

    {:noreply,
     socket
     |> assign(editing: clip)
     |> assign_edit_form(%{
       "name" => clip.name,
       "kind" => clip.kind,
       "cues" => Enum.join(clip.cues || [], ", ")
     })}
  end

  def handle_event("cancel_edit", _params, socket),
    do: {:noreply, socket |> assign(editing: nil) |> assign_edit_form(nil)}

  def handle_event("validate_edit", %{"clip" => params}, socket),
    do: {:noreply, assign_edit_form(socket, params)}

  def handle_event("save_edit", %{"clip" => params}, %{assigns: %{editing: %{} = clip}} = socket) do
    attrs = %{name: params["name"], kind: params["kind"], cues: parse_cues(params["cues"])}

    case Library.update_clip(clip, attrs) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> put_flash(:info, "Saved #{updated.name}.")
         |> assign(editing: nil)
         |> assign_edit_form(nil)
         # Re-sorted by name, so reload the list.
         |> stream(:clips, Library.list_clips(), reset: true)}

      {:error, changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, "Could not save: " <> error_text(changeset))
         |> assign_edit_form(params)}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    clip = Library.get_clip!(id)
    {:ok, _} = Library.delete_clip(clip)

    socket =
      if socket.assigns.editing && socket.assigns.editing.id == clip.id,
        do: socket |> assign(editing: nil) |> assign_edit_form(nil),
        else: socket

    {:noreply, socket |> put_flash(:info, "Deleted #{clip.name}.") |> stream_delete(:clips, clip)}
  end

  defp upload(socket, params) do
    results =
      consume_uploaded_entries(socket, :clip, fn %{path: path}, entry ->
        name =
          case String.trim(params["name"] || "") do
            "" -> entry.client_name |> Path.rootname()
            name -> name
          end

        attrs = %{path: path, name: name, kind: params["kind"]}

        attrs =
          case parse_cues(params["cues"]) do
            [] -> attrs
            cues -> Map.put(attrs, :cues, cues)
          end

        {:ok, Library.add_clip_from_upload(attrs)}
      end)

    case results do
      [{:ok, clip}] ->
        {:noreply,
         socket
         |> put_flash(:info, "Added #{clip.name}.")
         |> assign(upload_error: nil)
         |> assign_upload_form(%{"name" => "", "kind" => params["kind"], "cues" => ""})
         |> stream_insert(:clips, clip)}

      [{:error, changeset}] ->
        {:noreply, assign(socket, upload_error: error_text(changeset))}

      [] ->
        {:noreply, assign(socket, upload_error: "Choose an audio file first.")}
    end
  end

  defp parse_cues(nil), do: []

  defp parse_cues(text) do
    text |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  defp error_text(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp upload_error_text(:too_large),
    do: "That file is larger than #{div(@max_size, 1_000_000)} MB."

  defp upload_error_text(:not_accepted), do: "That is not a supported audio file type."
  defp upload_error_text(:too_many_files), do: "Upload one file at a time."
  defp upload_error_text(other), do: "Upload failed: #{inspect(other)}"

  ## Render

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:library}>
      <.header>
        Clip library
        <:subtitle>
          Intros, outros, sound effects and music, played by name from your scripts.
        </:subtitle>
      </.header>

      <div class="space-y-6">
        <p id="library-note" class="alert alert-info alert-soft text-sm">
          <.icon name="hero-information-circle" class="size-5" />
          No music or sound effects are bundled with Promptly. Upload your own, and make sure you have the rights to use them.
        </p>

        <section id="section-upload" class="card border border-base-300 bg-base-100 shadow-sm">
          <div class="card-body gap-2">
            <h2 class="card-title">
              <.icon name="hero-arrow-up-tray" class="size-5 text-primary" /> Upload a clip
            </h2>
            <.form
              for={@upload_form}
              id="upload-form"
              phx-change="validate_upload"
              phx-submit="upload"
            >
              <div class="fieldset mb-2">
                <label for={@uploads.clip.ref} class="label mb-1">
                  Audio file (WAV, MP3, M4A, OGG, FLAC and similar; up to {@max_mb} MB)
                </label>
                <.live_file_input upload={@uploads.clip} class="file-input w-full" />
              </div>
              <div
                :for={entry <- @uploads.clip.entries}
                id={"entry-#{entry.ref}"}
                class="mb-2 flex items-center gap-3 text-sm"
              >
                <.icon name="hero-musical-note" class="size-4" />
                <span class="flex-1">{entry.client_name}</span>
                <progress class="progress w-32" value={entry.progress} max="100">
                  {entry.progress}%
                </progress>
                <button
                  type="button"
                  phx-click="cancel_upload"
                  phx-value-ref={entry.ref}
                  class="btn btn-ghost btn-xs"
                  aria-label="Remove file"
                >
                  <.icon name="hero-x-mark" class="size-4" />
                </button>
                <span :for={err <- upload_errors(@uploads.clip, entry)} class="text-error">
                  {upload_error_text(err)}
                </span>
              </div>
              <p :for={err <- upload_errors(@uploads.clip)} class="mb-2 text-sm text-error">
                {upload_error_text(err)}
              </p>
              <div class="grid gap-x-4 sm:grid-cols-3">
                <.input
                  field={@upload_form[:name]}
                  label="Name"
                  placeholder="Defaults to the file name"
                />
                <.input field={@upload_form[:kind]} type="select" label="Kind" options={@kinds} />
                <.input
                  field={@upload_form[:cues]}
                  label="Cues"
                  placeholder="music, theme"
                />
              </div>
              <p class="mb-2 text-sm opacity-70">
                Cues are the names a script can use in brackets, comma separated. A clip with the cue
                <code>music</code>
                plays for <code>[music]</code>. Left empty, the clip's name is its cue.
              </p>
              <p
                :if={@upload_error}
                id="upload-error"
                class="mb-2 flex items-center gap-2 text-sm text-error"
              >
                <.icon name="hero-x-circle" class="size-5" /> {@upload_error}
              </p>
              <button
                type="submit"
                id="upload-submit"
                class="btn btn-primary"
                phx-disable-with="Uploading..."
              >
                <.icon name="hero-arrow-up-tray" class="size-5" /> Add clip
              </button>
            </.form>
          </div>
        </section>

        <section
          :if={@editing}
          id="section-edit"
          class="card border border-primary bg-base-100 shadow-sm"
        >
          <div class="card-body gap-2">
            <h2 class="card-title">
              <.icon name="hero-pencil-square" class="size-5 text-primary" /> Edit {@editing.name}
            </h2>
            <.form
              for={@edit_form}
              id="edit-form"
              phx-change="validate_edit"
              phx-submit="save_edit"
            >
              <div class="grid gap-x-4 sm:grid-cols-3">
                <.input field={@edit_form[:name]} label="Name" />
                <.input field={@edit_form[:kind]} type="select" label="Kind" options={@kinds} />
                <.input field={@edit_form[:cues]} label="Cues (comma separated)" />
              </div>
              <div class="flex gap-2">
                <button type="submit" id="edit-save" class="btn btn-primary">
                  <.icon name="hero-check" class="size-5" /> Save
                </button>
                <button type="button" id="edit-cancel" phx-click="cancel_edit" class="btn">
                  Cancel
                </button>
              </div>
            </.form>
          </div>
        </section>

        <section id="section-clips" class="card border border-base-300 bg-base-100 shadow-sm">
          <div class="card-body gap-2">
            <h2 class="card-title">
              <.icon name="hero-musical-note" class="size-5 text-primary" /> Clips
            </h2>
            <ul id="clips" phx-update="stream" class="divide-y divide-base-300">
              <li id="clips-empty" class="hidden py-3 text-sm opacity-70 only:block">
                No clips yet.
              </li>
              <li
                :for={{dom_id, clip} <- @streams.clips}
                id={dom_id}
                class="flex flex-wrap items-center gap-3 py-3"
              >
                <div class="min-w-48 flex-1">
                  <p class="flex flex-wrap items-center gap-2 font-medium">
                    {clip.name}
                    <span id={"kind-#{clip.id}"} class="badge badge-soft badge-primary">
                      {clip.kind}
                    </span>
                    <span id={"duration-#{clip.id}"} class="text-sm font-normal opacity-70">
                      {format_duration(clip.duration_ms)}
                    </span>
                  </p>
                  <p id={"cues-#{clip.id}"} class="text-sm opacity-70">
                    Cues: <span :if={clip.cues in [nil, []]}>none</span>
                    <code :for={cue <- clip.cues || []} class="mr-1">[{cue}]</code>
                  </p>
                </div>
                <audio
                  id={"player-#{clip.id}"}
                  controls
                  preload="none"
                  src={~p"/media/clips/#{clip.id}"}
                  class="h-10 max-w-full"
                ></audio>
                <button
                  type="button"
                  id={"edit-clip-#{clip.id}"}
                  phx-click="edit"
                  phx-value-id={clip.id}
                  class="btn btn-ghost btn-sm"
                  aria-label={"Edit #{clip.name}"}
                >
                  <.icon name="hero-pencil-square" class="size-4" />
                </button>
                <button
                  type="button"
                  id={"delete-clip-#{clip.id}"}
                  phx-click="delete"
                  phx-value-id={clip.id}
                  data-confirm={"Delete #{clip.name}? Shows and cue choices that use it lose it."}
                  class="btn btn-ghost btn-sm text-error"
                  aria-label={"Delete #{clip.name}"}
                >
                  <.icon name="hero-trash" class="size-4" />
                </button>
              </li>
            </ul>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
