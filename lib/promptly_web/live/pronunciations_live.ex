defmodule PromptlyWeb.PronunciationsLive do
  use PromptlyWeb, :live_view

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, page_title: "Pronunciations")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:pronunciations}>
      <.header>
        Pronunciations
        <:subtitle>The shared list, used by every show and one-off.</:subtitle>
      </.header>

      <div class="space-y-4">
        <div id="pronunciation-hint" class="alert alert-info alert-soft text-sm">
          <.icon name="hero-information-circle" class="size-5" />
          <span>
            An entry replaces the written term with the spoken form <strong>only in the text sent to TTS</strong>.
            Your script and show notes are not changed. Matching is whole-word and case-insensitive.
            Each show also has its own list on its <.link navigate={~p"/shows"} class="link">show page</.link>; a show's entry beats the shared one.
          </span>
        </div>

        <section class="card border border-base-300 bg-base-100 shadow-sm">
          <div class="card-body">
            <.live_component
              module={PromptlyWeb.PronunciationsComponent}
              id="shared-pron"
              show_id={nil}
            />
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
