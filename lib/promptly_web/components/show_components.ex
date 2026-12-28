defmodule PromptlyWeb.ShowComponents do
  @moduledoc """
  Small helpers shared by the shows, library, pronunciations and settings pages:
  select options, a cover preview image and duration formatting.
  """
  use Phoenix.Component

  alias Promptly.Publishing.Categories
  alias Promptly.Rendering.Cover

  @doc """
  Grouped `<option>`s for a category select: one group per top-level category, holding the
  category itself and its subcategories.
  """
  def category_options do
    for {top, subs} <- Categories.tree() do
      {top, [{top, top} | Enum.map(subs, &{"#{top} › #{&1}", &1})]}
    end
  end

  @doc "Options for a cover style select (the value is the style name)."
  def cover_style_options, do: Enum.map(Cover.styles(), &{String.capitalize(&1), &1})

  @doc "Options for an intro/outro select from a list of clips."
  def clip_options(clips), do: Enum.map(clips, &{&1.name, &1.id})

  @doc ~s|"12.4 s" or "1:05" for a duration in milliseconds.|
  def format_duration(nil), do: "unknown"

  def format_duration(ms) when ms < 60_000, do: "#{Float.round(ms / 1000, 1)} s"

  def format_duration(ms) do
    seconds = div(ms, 1000)

    "#{div(seconds, 60)}:#{seconds |> rem(60) |> Integer.to_string() |> String.pad_leading(2, "0")}"
  end

  @doc "A JPEG as a `data:` URL, for an `<img>`."
  def data_url(jpeg) when is_binary(jpeg), do: "data:image/jpeg;base64," <> Base.encode64(jpeg)

  @doc "Cover preview image, or a placeholder while it renders."
  attr :id, :string, required: true
  attr :src, :string, default: nil
  attr :error, :string, default: nil

  def cover_preview(assigns) do
    ~H"""
    <div id={@id} class="w-40">
      <img
        :if={@src}
        id={"#{@id}-img"}
        src={@src}
        alt="Cover art preview"
        class="aspect-square w-40 rounded-xl border border-base-300 object-cover shadow-sm"
      />
      <div
        :if={!@src}
        class="grid aspect-square w-40 place-items-center rounded-xl border border-dashed border-base-300 text-xs opacity-60"
      >
        {@error || "Preview loading…"}
      </div>
    </div>
    """
  end
end

defmodule PromptlyWeb.PronunciationsComponent do
  @moduledoc """
  The add / edit / delete UI for one pronunciation list. `show_id` nil is the shared list.
  Pronunciations only change the text sent to TTS: whole-word, case-insensitive.
  """
  use PromptlyWeb, :live_component

  alias Promptly.Shows
  alias Promptly.Shows.Pronunciation

  @impl true
  def update(assigns, socket) do
    first? = not Map.has_key?(socket.assigns, :editing)

    socket =
      socket
      |> assign(:show_id, assigns.show_id)
      |> assign(:id, assigns.id)

    socket =
      if first? do
        socket
        |> assign(:editing, nil)
        |> assign_form(%Pronunciation{show_id: assigns.show_id})
        |> stream(:pronunciations, Shows.list_pronunciations(assigns.show_id))
      else
        socket
      end

    {:ok, socket}
  end

  defp assign_form(socket, %Pronunciation{} = p, attrs \\ %{}) do
    assign(socket, :form, to_form(Shows.change_pronunciation(p, attrs), as: :pronunciation))
  end

  @impl true
  def handle_event("validate", %{"pronunciation" => params}, socket) do
    changeset =
      (socket.assigns.editing || %Pronunciation{show_id: socket.assigns.show_id})
      |> Shows.change_pronunciation(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset, as: :pronunciation))}
  end

  def handle_event("save", %{"pronunciation" => params}, socket) do
    params = Map.put(params, "show_id", socket.assigns.show_id)

    result =
      case socket.assigns.editing do
        nil -> Shows.create_pronunciation(params)
        p -> Shows.update_pronunciation(p, params)
      end

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> stream_insert(:pronunciations, saved, at: 0)
         |> reset_form()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :pronunciation))}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    p = Shows.get_pronunciation!(id)

    if p.show_id == socket.assigns.show_id do
      {:noreply, socket |> assign(:editing, p) |> assign_form(p)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel", _params, socket), do: {:noreply, reset_form(socket)}

  def handle_event("delete", %{"id" => id}, socket) do
    p = Shows.get_pronunciation!(id)

    if p.show_id == socket.assigns.show_id do
      {:ok, _} = Shows.delete_pronunciation(p)

      {:noreply,
       socket
       |> stream_delete(:pronunciations, p)
       |> then(fn s ->
         if s.assigns.editing && s.assigns.editing.id == p.id, do: reset_form(s), else: s
       end)}
    else
      {:noreply, socket}
    end
  end

  defp reset_form(socket) do
    socket
    |> assign(:editing, nil)
    |> assign_form(%Pronunciation{show_id: socket.assigns.show_id})
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.form
        for={@form}
        id={"#{@id}-form"}
        phx-target={@myself}
        phx-change="validate"
        phx-submit="save"
        class="grid items-start gap-x-3 sm:grid-cols-[1fr_1fr_auto]"
      >
        <.input field={@form[:term]} label="Written as" placeholder="GPU" autocomplete="off" />
        <.input
          field={@form[:spoken]}
          label="Spoken as"
          placeholder="gee pee you"
          autocomplete="off"
        />
        <div class="flex gap-2 sm:mt-7">
          <button type="submit" id={"#{@id}-save"} class="btn btn-primary">
            <.icon name={if @editing, do: "hero-check", else: "hero-plus"} class="size-5" />
            {if @editing, do: "Save", else: "Add"}
          </button>
          <button
            :if={@editing}
            type="button"
            id={"#{@id}-cancel"}
            phx-click="cancel"
            phx-target={@myself}
            class="btn"
          >
            Cancel
          </button>
        </div>
      </.form>

      <ul id={"#{@id}-list"} phx-update="stream" class="divide-y divide-base-300">
        <li id={"#{@id}-empty"} class="hidden py-3 text-sm opacity-70 only:block">
          No entries yet.
        </li>
        <li
          :for={{dom_id, p} <- @streams.pronunciations}
          id={dom_id}
          class="flex items-center gap-3 py-2"
        >
          <span class="font-mono">{p.term}</span>
          <.icon name="hero-arrow-right" class="size-4 opacity-60" />
          <span class="flex-1">{p.spoken}</span>
          <button
            type="button"
            id={"edit-pron-#{p.id}"}
            phx-click="edit"
            phx-value-id={p.id}
            phx-target={@myself}
            class="btn btn-ghost btn-sm"
            aria-label={"Edit #{p.term}"}
          >
            <.icon name="hero-pencil-square" class="size-4" />
          </button>
          <button
            type="button"
            id={"delete-pron-#{p.id}"}
            phx-click="delete"
            phx-value-id={p.id}
            phx-target={@myself}
            data-confirm={"Delete the entry for #{p.term}?"}
            class="btn btn-ghost btn-sm text-error"
            aria-label={"Delete #{p.term}"}
          >
            <.icon name="hero-trash" class="size-4" />
          </button>
        </li>
      </ul>
    </div>
    """
  end
end
