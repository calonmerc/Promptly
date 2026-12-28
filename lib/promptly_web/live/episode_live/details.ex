defmodule PromptlyWeb.EpisodeLive.Details do
  @moduledoc """
  Episode details: title, author, author email, explicit flag and cover style.

  A field left blank inherits: from the show for an episode in a show, then from the system
  defaults (the one-offs settings); one-offs use the system defaults directly. See
  `Promptly.Episodes.Metadata`.
  """
  use PromptlyWeb, :live_view

  import PromptlyWeb.EpisodeComponents, only: [steps: 1, status_badge: 1]
  import PromptlyWeb.ShowComponents, only: [cover_style_options: 0]

  alias Promptly.{Episodes, Publishing}
  alias Promptly.Episodes.{Episode, Metadata}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    with {int, ""} <- Integer.parse(id),
         %Episode{} = episode <- Episodes.get_episode(int) do
      {:ok,
       socket
       |> assign(page_title: "Details")
       |> assign_episode(episode)}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That episode does not exist.")
         |> push_navigate(to: ~p"/")}
    end
  end

  defp assign_episode(socket, episode) do
    assign(socket,
      episode: episode,
      form: to_form(Episodes.change_episode(episode), as: :episode),
      resolved: Metadata.resolve(episode),
      parent: Metadata.parent(episode)
    )
  end

  @impl true
  def handle_event("validate", %{"episode" => params}, socket) do
    form =
      socket.assigns.episode
      |> Episodes.change_episode(params)
      |> to_form(as: :episode, action: :validate)

    {:noreply, assign(socket, form: form)}
  end

  def handle_event("save", %{"episode" => params}, socket) do
    case Episodes.update_episode(socket.assigns.episode, Map.take(params, editable())) do
      {:ok, episode} ->
        {:noreply,
         socket |> assign_episode(episode) |> put_flash(:info, "Episode details saved.")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :episode))}
    end
  end

  defp editable, do: ~w(title author author_email explicit cover_style)

  ## Rendering helpers

  defp source_label(:episode, _episode), do: "set on this episode"
  defp source_label(:show, %{show: %{name: name}}), do: "from the show “#{name}”"
  defp source_label(:system, _episode), do: "from the system defaults (Settings)"
  defp source_label(nil, _episode), do: "not set anywhere"

  defp shown(nil), do: "nothing"
  defp shown(true), do: "yes"
  defp shown(false), do: "no"
  defp shown(value), do: value

  defp explicit_options, do: [{"Yes (explicit)", "true"}, {"No", "false"}]

  attr :field, :atom, required: true
  attr :parent, :map, required: true
  attr :episode, :map, required: true

  defp inherit_hint(assigns) do
    ~H"""
    <p id={"hint-#{@field}"} class="-mt-1 mb-3 text-sm opacity-70">
      Leave blank to use <span class="font-medium">{shown(@parent[@field].value)}</span>
      <span class="opacity-80">({source_label(@parent[@field].source, @episode)})</span>.
    </p>
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        cover_styles: cover_style_options(),
        owner_warning: Publishing.owner_email_warning()
      )

    ~H"""
    <Layouts.app flash={@flash} active={:episodes}>
      <div class="space-y-6">
        <div class="flex flex-wrap items-center gap-3">
          <div class="space-y-1">
            <h1 id="episode-title" class="text-2xl font-bold">
              {Metadata.values(@episode).title || "Untitled episode"}
            </h1>
            <p class="text-sm opacity-70">
              {if @episode.show, do: @episode.show.name, else: "One-off"}
              <span :if={@episode.number}> · Episode {@episode.number}</span>
            </p>
          </div>
          <.status_badge status={@episode.status} />
          <div class="ml-auto"><.steps episode={@episode} current={:details} /></div>
        </div>

        <section class="max-w-2xl space-y-4 rounded-box border border-base-300 bg-base-100 p-5">
          <p id="inherit-explainer" class="text-sm opacity-80">
            Anything you leave blank is filled in automatically:
            <%= if @episode.show do %>
              from the show “{@episode.show.name}”, and if the show doesn't set it either, from the system defaults.
            <% else %>
              from the system defaults, because this is a one-off.
            <% end %>
          </p>

          <.form
            for={@form}
            id="episode-details-form"
            phx-change="validate"
            phx-submit="save"
          >
            <.input field={@form[:title]} type="text" label="Title" />
            <.inherit_hint field={:title} parent={@parent} episode={@episode} />

            <.input field={@form[:author]} type="text" label="Author" />
            <.inherit_hint field={:author} parent={@parent} episode={@episode} />

            <.input field={@form[:author_email]} type="email" label="Author email" />
            <.inherit_hint field={:author_email} parent={@parent} episode={@episode} />
            <p id="email-warning" class="-mt-1 mb-3 text-sm text-warning">
              An email set on this episode is written into the public feed item. {@owner_warning}
            </p>

            <.input
              field={@form[:explicit]}
              type="select"
              label="Explicit"
              prompt="Inherit"
              options={explicit_options()}
            />
            <.inherit_hint field={:explicit} parent={@parent} episode={@episode} />

            <.input
              field={@form[:cover_style]}
              type="select"
              label="Cover style"
              prompt="Inherit"
              options={@cover_styles}
            />
            <.inherit_hint field={:cover_style} parent={@parent} episode={@episode} />

            <div class="mt-4 flex items-center gap-3">
              <.button id="save-details" variant="primary" phx-disable-with="Saving…">
                Save details
              </.button>
              <.link navigate={~p"/"} class="btn btn-ghost">Back to episodes</.link>
            </div>
          </.form>
        </section>

        <section id="effective-values" class="max-w-2xl rounded-box border border-base-300 p-5">
          <h2 class="mb-2 text-sm font-semibold uppercase tracking-wide opacity-60">
            What will be used
          </h2>
          <dl class="grid grid-cols-[8rem_1fr] gap-x-4 gap-y-1 text-sm">
            <%= for {field, label} <- [title: "Title", author: "Author", author_email: "Author email", explicit: "Explicit", cover_style: "Cover style"] do %>
              <dt class="opacity-70">{label}</dt>
              <dd id={"effective-#{field}"}>
                {shown(@resolved[field].value)}
                <span class="opacity-60">({source_label(@resolved[field].source, @episode)})</span>
              </dd>
            <% end %>
          </dl>
          <p class="mt-3 text-sm opacity-70">
            Used for the MP3 tags, the cover and the feed item. Already rendered versions keep
            what they were made with; render again to apply changes.
          </p>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
