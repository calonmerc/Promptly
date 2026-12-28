defmodule PromptlyWeb.ShowsLive.Edit do
  use PromptlyWeb, :live_view

  import PromptlyWeb.ShowComponents

  alias Promptly.{Episodes, Library, Publishing, Rendering.Cover, Shows}
  alias Promptly.Shows.Show

  @impl true
  def mount(params, _session, socket) do
    case load_show(socket.assigns.live_action, params) do
      {:ok, show} ->
        {:ok, init(socket, show)}

      :error ->
        {:ok,
         socket
         |> put_flash(:error, "That show does not exist.")
         |> push_navigate(to: ~p"/shows")}
    end
  end

  defp load_show(:new, _params),
    do: {:ok, %Show{language: "en", cover_style: Cover.default_style()}}

  defp load_show(:edit, %{"id" => id}) do
    with {int, ""} <- Integer.parse(id),
         %Show{} = show <- Shows.get_show(int) do
      {:ok, show}
    else
      _ -> :error
    end
  end

  defp init(socket, show) do
    socket =
      socket
      |> assign(
        show: show,
        page_title: if(show.id, do: show.name, else: "New show"),
        # An existing slug is the feed URL and must not change by itself.
        slug_touched: show.id != nil,
        preview_src: nil,
        preview_error: nil,
        preview_ref: nil,
        preview_key: nil,
        intro_options: clip_options(Library.list_clips(kind: "intro")),
        outro_options: clip_options(Library.list_clips(kind: "outro"))
      )
      |> assign_form(Shows.change_show(show))
      |> assign_feed()
      |> stream(:episodes, if(show.id, do: Episodes.list_episodes(show_id: show.id), else: []))

    if connected?(socket), do: request_preview(socket), else: socket
  end

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset, as: :show))

  defp assign_feed(%{assigns: %{show: %Show{id: id, publishable: true} = show}} = socket)
       when not is_nil(id) do
    assign(socket,
      feed_url: Publishing.feed_url(show),
      feed_status: Publishing.validate_feed_ready(show)
    )
  end

  defp assign_feed(socket), do: assign(socket, feed_url: nil, feed_status: nil)

  ## Cover preview

  defp request_preview(socket) do
    style = Ecto.Changeset.get_field(socket.assigns.form.source, :cover_style)
    name = Ecto.Changeset.get_field(socket.assigns.form.source, :name)
    key = {style, name}

    if key == socket.assigns.preview_key do
      socket
    else
      ref = make_ref()
      label = if name in [nil, ""], do: "Your show", else: name

      socket
      |> assign(preview_key: key, preview_ref: ref)
      |> start_async(:preview, fn ->
        {ref, Cover.preview(style, label, "Episode title")}
      end)
    end
  end

  @impl true
  def handle_async(:preview, {:ok, {ref, result}}, socket) do
    if ref == socket.assigns.preview_ref do
      case result do
        {:ok, jpeg} ->
          {:noreply, assign(socket, preview_src: data_url(jpeg), preview_error: nil)}

        {:error, message} ->
          {:noreply, assign(socket, preview_src: nil, preview_error: message)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_async(:preview, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, preview_src: nil, preview_error: "Preview failed.")}

  ## Events

  @impl true
  def handle_event("validate", %{"show" => params} = all, socket) do
    target = all["_target"]
    params = auto_slug(params, target, socket)

    changeset = socket.assigns.show |> Shows.change_show(params) |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> assign(slug_touched: socket.assigns.slug_touched or target == ["show", "slug"])
     |> assign_form(changeset)
     |> request_preview()}
  end

  def handle_event("save", %{"show" => params}, socket), do: save(socket, params)

  def handle_event("delete", _params, %{assigns: %{show: %Show{id: id} = show}} = socket)
      when not is_nil(id) do
    case Shows.delete_show(show) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Show deleted. Its episodes are now one-offs.")
         |> push_navigate(to: ~p"/shows")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not delete the show.")}
    end
  end

  defp auto_slug(params, ["show", "name"], %{assigns: %{slug_touched: false}}),
    do: Map.put(params, "slug", Shows.slugify(params["name"]))

  defp auto_slug(params, _target, _socket), do: params

  defp save(%{assigns: %{show: %Show{id: nil}}} = socket, params) do
    case Shows.create_show(params) do
      {:ok, show} ->
        {:noreply,
         socket
         |> put_flash(:info, "Show created.")
         |> push_navigate(to: ~p"/shows/#{show.id}")}

      {:error, changeset} ->
        {:noreply,
         socket |> put_flash(:error, "Could not save the show.") |> assign_form(changeset)}
    end
  end

  defp save(socket, params) do
    case Shows.update_show(socket.assigns.show, params) do
      {:ok, show} ->
        {:noreply,
         socket
         |> assign(show: show, page_title: show.name)
         |> put_flash(:info, "Show saved.")
         |> assign_form(Shows.change_show(show))
         |> assign_feed()}

      {:error, changeset} ->
        {:noreply,
         socket |> put_flash(:error, "Could not save the show.") |> assign_form(changeset)}
    end
  end

  ## Render

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        categories: category_options(),
        cover_styles: cover_style_options(),
        owner_warning: Publishing.owner_email_warning()
      )

    ~H"""
    <Layouts.app flash={@flash} active={:shows}>
      <.header>
        {if @show.id, do: @show.name, else: "New show"}
        <:subtitle>
          <.link navigate={~p"/shows"} id="back-to-shows" class="link">All shows</.link>
        </:subtitle>
      </.header>

      <div class="space-y-6">
        <.form for={@form} id="show-form" phx-change="validate" phx-submit="save" class="space-y-6">
          <section id="section-details" class="card border border-base-300 bg-base-100 shadow-sm">
            <div class="card-body gap-2">
              <h2 class="card-title">
                <.icon name="hero-microphone" class="size-5 text-primary" /> Details
              </h2>
              <div class="grid gap-x-4 sm:grid-cols-2">
                <.input field={@form[:name]} label="Name" phx-debounce="300" />
                <.input field={@form[:slug]} label="Slug (used in the feed URL)" autocomplete="off" />
              </div>
              <.input field={@form[:description]} type="textarea" label="Description" rows="3" />
              <div class="grid gap-x-4 sm:grid-cols-2">
                <.input field={@form[:author]} label="Author" />
                <.input field={@form[:language]} label="Language" placeholder="en" />
                <.input
                  field={@form[:category]}
                  type="select"
                  label="Category"
                  prompt="No category"
                  options={@categories}
                />
              </div>
              <.input field={@form[:owner_email]} type="email" label="Owner email" />
              <p
                id="owner-email-warning"
                class="-mt-1 mb-2 flex items-center gap-2 text-sm text-warning"
              >
                <.icon name="hero-exclamation-triangle" class="size-4" />
                {@owner_warning}
              </p>
              <.input field={@form[:explicit]} type="checkbox" label="Contains explicit content" />
              <.input field={@form[:publishable]} type="checkbox" label="Publishable" />
              <p id="publishable-help" class="-mt-1 text-sm opacity-70">
                Publishable shows get a public RSS feed once you publish an episode.
                Private shows have no feed: nothing is uploaded and nobody outside this server can see them.
              </p>
            </div>
          </section>

          <section id="section-look" class="card border border-base-300 bg-base-100 shadow-sm">
            <div class="card-body gap-2">
              <h2 class="card-title">
                <.icon name="hero-photo" class="size-5 text-primary" /> Cover and clips
              </h2>
              <div class="flex flex-wrap items-start gap-6">
                <.cover_preview id="cover-preview" src={@preview_src} error={@preview_error} />
                <div class="min-w-64 flex-1">
                  <.input
                    field={@form[:cover_style]}
                    type="select"
                    label="Cover style"
                    prompt={"Default (#{Cover.default_style()})"}
                    options={@cover_styles}
                  />
                  <p class="text-sm opacity-70">
                    Episode covers draw the title and show name over this background.
                  </p>
                </div>
              </div>
              <div class="grid gap-x-4 sm:grid-cols-2">
                <.input
                  field={@form[:intro_clip_id]}
                  type="select"
                  label="Intro clip"
                  prompt="None"
                  options={@intro_options}
                />
                <.input
                  field={@form[:outro_clip_id]}
                  type="select"
                  label="Outro clip"
                  prompt="None"
                  options={@outro_options}
                />
              </div>
              <p class="text-sm opacity-70">
                Clips come from the <.link navigate={~p"/library"} class="link">library</.link>.
              </p>
            </div>
          </section>

          <div class="flex items-center justify-between gap-3">
            <button
              :if={@show.id}
              type="button"
              id="delete-show"
              phx-click="delete"
              data-confirm="Delete this show? Its episodes become one-offs; its pronunciations are deleted."
              class="btn btn-outline btn-error"
            >
              <.icon name="hero-trash" class="size-5" /> Delete
            </button>
            <span :if={!@show.id}></span>
            <button
              type="submit"
              id="save-show"
              class="btn btn-primary"
              phx-disable-with="Saving..."
            >
              <.icon name="hero-check" class="size-5" />
              {if @show.id, do: "Save show", else: "Create show"}
            </button>
          </div>
        </.form>

        <section
          :if={@show.id && @show.publishable}
          id="section-feed"
          class="card border border-base-300 bg-base-100 shadow-sm"
        >
          <div class="card-body gap-2">
            <h2 class="card-title">
              <.icon name="hero-rss" class="size-5 text-primary" /> Feed
            </h2>
            <p class="break-all text-sm">
              Feed URL: <a id="feed-url" href={@feed_url} class="link">{@feed_url}</a>
            </p>
            <p
              :if={@feed_status == :ok}
              id="feed-ready"
              class="flex items-center gap-2 text-sm text-success"
            >
              <.icon name="hero-check-circle" class="size-5" /> Ready to publish.
            </p>
            <div :if={match?({:error, _}, @feed_status)} id="feed-problems" class="text-sm">
              <p class="flex items-center gap-2 text-warning">
                <.icon name="hero-exclamation-triangle" class="size-5" /> Not ready yet:
              </p>
              <ul class="ml-7 list-disc">
                <li :for={message <- elem(@feed_status, 1)}>{message}</li>
              </ul>
            </div>
          </div>
        </section>

        <section
          :if={@show.id}
          id="section-pronunciations"
          class="card border border-base-300 bg-base-100 shadow-sm"
        >
          <div class="card-body gap-2">
            <h2 class="card-title">
              <.icon name="hero-chat-bubble-bottom-center-text" class="size-5 text-primary" />
              Pronunciations for this show
            </h2>
            <p class="text-sm opacity-70">
              Applied only to the text sent to TTS (whole-word, case-insensitive). An entry here beats the
              same term in the <.link navigate={~p"/pronunciations"} class="link">shared list</.link>.
            </p>
            <.live_component
              module={PromptlyWeb.PronunciationsComponent}
              id="show-pron"
              show_id={@show.id}
            />
          </div>
        </section>

        <section
          :if={@show.id}
          id="section-episodes"
          class="card border border-base-300 bg-base-100 shadow-sm"
        >
          <div class="card-body gap-2">
            <h2 class="card-title">
              <.icon name="hero-queue-list" class="size-5 text-primary" /> Episodes
            </h2>
            <ul id="show-episodes" phx-update="stream" class="divide-y divide-base-300">
              <li id="show-episodes-empty" class="hidden py-3 text-sm opacity-70 only:block">
                No episodes yet. <.link navigate={~p"/episodes/new"} class="link">Create one</.link>.
              </li>
              <li
                :for={{dom_id, e} <- @streams.episodes}
                id={dom_id}
                class="flex flex-wrap items-center gap-3 py-2"
              >
                <.link navigate={~p"/episodes/#{e.id}/review"} class="link flex-1 font-medium">
                  <span :if={e.number} class="opacity-60">#{e.number}</span> {e.title}
                </.link>
                <span class="badge badge-ghost">{e.status}</span>
                <.link navigate={~p"/episodes/#{e.id}/render"} class="btn btn-ghost btn-xs">
                  Render
                </.link>
                <.link navigate={~p"/episodes/#{e.id}/publish"} class="btn btn-ghost btn-xs">
                  Publish
                </.link>
              </li>
            </ul>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
